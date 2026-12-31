/// 知识库服务：增量索引、混合检索、RAG 流式问答、语义降级。
library;

import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/backend/engine/engine.dart';
import 'package:smart_minutes_flutter/backend/engine/mock/mock_engine.dart';
import 'package:smart_minutes_flutter/backend/kb/chunking.dart';
import 'package:smart_minutes_flutter/backend/kb/embedding.dart';
import 'package:smart_minutes_flutter/backend/kb/kb_service.dart';
import 'package:smart_minutes_flutter/backend/kb/kb_store.dart';
import 'package:smart_minutes_flutter/backend/storage/app_database.dart';
import 'package:smart_minutes_flutter/backend/storage/meeting_repository.dart';
import 'package:smart_minutes_flutter/core/config/app_config.dart';
import 'package:smart_minutes_flutter/domain/enums.dart';
import 'package:smart_minutes_flutter/domain/meeting.dart';
import 'package:smart_minutes_flutter/domain/segment.dart';
import 'package:smart_minutes_flutter/domain/speaker.dart';

TranscriptSegment _seg(
  String meetingId,
  int index, {
  String speakerId = 'spk_1',
  String? speakerName,
  required String text,
}) {
  return TranscriptSegment(
    meetingId: meetingId,
    segmentId: 'seg_$index',
    ordinal: index,
    speakerId: speakerId,
    speakerName: speakerName,
    text: text,
    startTime: index * 4000,
    endTime: index * 4000 + 4000,
    confidence: 0.9,
    seqStart: index * 10,
    seqEnd: index * 10 + 9,
  );
}

Meeting _meeting({
  required String id,
  required String title,
  String? minutes,
  List<TranscriptSegment> segments = const <TranscriptSegment>[],
}) {
  return Meeting(
    id: id,
    title: title,
    createdAt: DateTime.utc(2026, 10, 1),
    durationMs: 1800000,
    sampleRate: 16000,
    speakerCount: 1,
    minutesMd: minutes,
    status: MeetingStatus.minutesReady,
    source: MeetingSource.microphone,
    finalizeStatus: FinalizeStatus.done,
    transcriptSource: TranscriptSource.filetrans,
    audioStatus: AudioStatus.done,
    audioBytes: 0,
    minutesPartial: false,
    segments: segments,
    speakers: const <Speaker>[],
  );
}

/// 记录最后一次 chatStream 的消息，并按固定回复流式吐出。
class _RecordingEngine extends MockEngine {
  _RecordingEngine() : super(llmReply: '根据资料，Q4 市场预算追加 20% [1]。');

  List<LlmMessage>? lastMessages;
  int chatCalls = 0;
  bool throwOnChat = false;

  @override
  Stream<String> chatStream(List<LlmMessage> messages, {LlmOptions? options}) async* {
    chatCalls++;
    lastMessages = messages;
    if (throwOnChat) throw StateError('LLM 不可用');
    yield* super.chatStream(messages, options: options);
  }
}

/// 关键词语义向量（dim=2）：预算/花费/报销 → [1,0]；客户/续约 → [0,1]；其它 → [0.6,0.8]。
class _KeywordEmbedding implements EmbeddingProvider {
  _KeywordEmbedding({this.fail = false, this.model = 'fake-semantic'});

  final bool fail;
  final String model;
  int calls = 0;

  @override
  String get modelId => model;

  @override
  int get dim => 2;

  @override
  Future<List<Float32List>> embed(List<String> inputs) async {
    calls++;
    if (fail) throw StateError('embed 服务不可用');
    return inputs.map((String text) {
      if (text.contains('预算') || text.contains('花费') || text.contains('报销')) {
        return Float32List.fromList(<double>[1, 0]);
      }
      if (text.contains('客户') || text.contains('续约')) {
        return Float32List.fromList(<double>[0, 1]);
      }
      return Float32List.fromList(<double>[0.6, 0.8]);
    }).toList(growable: false);
  }
}

void main() {
  late AppDatabase db;
  late DriftMeetingRepository repo;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = DriftMeetingRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  KbService buildService({
    Engine? engine,
    EmbeddingProvider? semanticEmbedding,
  }) {
    return KbService(
      store: KbStore(db),
      persistence: repo,
      engine: engine ?? _RecordingEngine(),
      cfg: AppConfig.defaults(),
      semanticEmbedding: semanticEmbedding,
    );
  }

  Future<void> seedBaseline() async {
    await repo.saveMeeting(
      _meeting(
        id: 'm1',
        title: 'Q4 预算评审',
        minutes: '# 核心结论\n\n本次会议确认 Q4 市场预算追加 20%。\n\n## 行动项\n\n- 张三负责接口联调',
        segments: <TranscriptSegment>[
          _seg('m1', 0, speakerName: '张三', text: '报销流程需要财务审批后提交'),
        ],
      ),
    );
    await repo.saveMeeting(
      _meeting(
        id: 'm2',
        title: '客户回访',
        minutes: '# 核心结论\n\n客户满意度回访确认续约意向明确。',
      ),
    );
  }

  group('索引（本地哈希）', () {
    test('syncIndex 为全部会议建索引；再次同步全部跳过', () async {
      await seedBaseline();
      final KbService kb = buildService();
      final List<KbIndexProgress> progress = <KbIndexProgress>[];

      final KbIndexResult first = await kb.syncIndex(onProgress: progress.add);
      expect(first.totalMeetings, 2);
      expect(first.indexedMeetings, 2);
      expect(first.skippedMeetings, 0);
      expect(first.failedMeetings, 0);
      expect(first.cancelled, isFalse);
      expect(first.semanticModel, isNull);
      final int expectedChunks =
          chunkMeeting((await repo.loadMeeting('m1'))!).length +
          chunkMeeting((await repo.loadMeeting('m2'))!).length;
      expect(first.chunkCount, expectedChunks);
      expect(progress, isNotEmpty);
      expect(progress.last.processed, 2);
      expect(progress.last.fraction, 1);

      final KbIndexStats stats = await kb.stats();
      expect(stats.meetingCount, 2);
      expect(stats.indexedMeetings, 2);
      expect(stats.chunkCount, expectedChunks);
      expect(stats.vectorCount, expectedChunks); // 每块 1 条本地哈希向量
      expect(stats.hasPendingWork, isFalse);

      final KbIndexResult second = await kb.syncIndex();
      expect(second.indexedMeetings, 0);
      expect(second.skippedMeetings, 2);
      expect(second.chunkCount, expectedChunks);
    });

    test('纪要更新后增量重建该会议，其它会议跳过', () async {
      await seedBaseline();
      final KbService kb = buildService();
      await kb.syncIndex();

      await repo.updateMinutes(
        'm1',
        minutesMd: '# 新结论\n\n决定追加市场预算并新增品牌投放。',
        status: MeetingStatus.minutesReady,
        minutesPartial: false,
      );
      final KbIndexResult result = await kb.syncIndex();
      expect(result.indexedMeetings, 1);
      expect(result.skippedMeetings, 1);

      final List<KbVectorRecord> vectors = await KbStore(db).loadAllVectors();
      final Iterable<String> texts =
          vectors.where((KbVectorRecord v) => v.model == kLocalHashModelId).map((KbVectorRecord v) => v.chunk.text);
      expect(texts.any((String t) => t.contains('新增品牌投放')), isTrue);
      expect(texts.any((String t) => t.contains('Q4 市场预算追加 20%')), isFalse);
    });

    test('删除会议后同步清理残留索引', () async {
      await seedBaseline();
      final KbService kb = buildService();
      await kb.syncIndex();
      await repo.deleteMeeting('m1');

      final KbIndexResult result = await kb.syncIndex();
      expect(result.indexedMeetings, 0);
      expect(result.skippedMeetings, 1);
      expect(result.chunkCount, chunkMeeting((await repo.loadMeeting('m2'))!).length);
      final KbIndexStats stats = await kb.stats();
      expect(stats.indexedMeetings, 1);
    });

    test('isCancelled 中途取消时保留已完成部分', () async {
      await seedBaseline();
      final KbService kb = buildService();
      int calls = 0;
      final KbIndexResult result = await kb.syncIndex(
        isCancelled: () => ++calls > 1,
      );
      expect(result.cancelled, isTrue);
      expect(result.indexedMeetings + result.skippedMeetings, lessThanOrEqualTo(2));
    });

    test('force=true 强制重建全部会议', () async {
      await seedBaseline();
      final KbService kb = buildService();
      await kb.syncIndex();
      final KbIndexResult forced = await kb.syncIndex(force: true);
      expect(forced.indexedMeetings, 2);
      expect(forced.skippedMeetings, 0);
    });
  });

  group('检索（本地哈希）', () {
    test('命中相关片段的纪要块，语义分为 null，分数来自本地词法分', () async {
      await seedBaseline();
      final KbService kb = buildService();
      await kb.syncIndex();

      final List<KbSearchHit> hits = await kb.search('市场预算');
      expect(hits, isNotEmpty);
      expect(hits.first.chunk.meetingId, 'm1');
      expect(hits.first.chunk.source, 'minutes');
      expect(hits.first.meetingTitle, 'Q4 预算评审');
      expect(hits.first.score, greaterThan(0.05));
      expect(hits.first.semanticScore, isNull);
      expect(hits.first.lexicalScore, greaterThan(0));
      expect(hits.first.sourceLabel, '纪要');
    });

    test('逐字稿命中（纪要中不含关键词）', () async {
      await seedBaseline();
      final KbService kb = buildService();
      await kb.syncIndex();

      final List<KbSearchHit> hits = await kb.search('报销流程');
      expect(hits, isNotEmpty);
      expect(hits.first.chunk.meetingId, 'm1');
      expect(hits.first.chunk.source, 'transcript');
      expect(hits.first.chunk.text, contains('报销流程需要财务审批'));
      expect(hits.first.chunk.startMs, 0);
      expect(hits.first.chunk.endMs, 4000);
      expect(hits.first.chunk.speaker, '张三');
      expect(hits.first.sourceLabel, '逐字稿');
    });

    test('meetingIds 限定检索范围', () async {
      await seedBaseline();
      final KbService kb = buildService();
      await kb.syncIndex();

      final List<KbSearchHit> hits = await kb.search('市场预算', meetingIds: <String>['m2']);
      expect(hits.every((KbSearchHit h) => h.chunk.meetingId == 'm2'), isTrue);
      final List<KbSearchHit> none = await kb.search('市场预算', meetingIds: <String>['nope']);
      expect(none, isEmpty);
    });

    test('空查询无结果；无索引时检索为空', () async {
      await seedBaseline();
      final KbService kb = buildService();
      expect(await kb.search('   '), isEmpty);
      expect(await kb.search('市场预算'), isEmpty); // 尚未同步索引
    });

    test('topK 限制返回条数', () async {
      await seedBaseline();
      final KbService kb = buildService();
      await kb.syncIndex();
      final List<KbSearchHit> hits = await kb.search('市场预算追加', topK: 1);
      expect(hits.length, 1);
    });
  });

  group('RAG 问答', () {
    test('缺 Key / Mock 引擎时自动不启用语义向量', () {
      final KbService kb = buildService();
      expect(kb.semanticModelId, isNull);
    });

    test('先产出检索来源，再流式产出答案，Prompt 带编号来源', () async {
      await seedBaseline();
      final _RecordingEngine engine = _RecordingEngine();
      final KbService kb = buildService(engine: engine);
      await kb.syncIndex();

      final List<KbAskEvent> events = await kb.askStream('市场预算追加了多少？').toList();
      expect(events.first, isA<KbAskSources>());
      final KbAskSources sources = events.first as KbAskSources;
      expect(sources.hits, isNotEmpty);
      expect(sources.hits.first.chunk.meetingId, 'm1');

      final String streamed = events
          .whereType<KbAskDelta>()
          .map((KbAskDelta d) => d.text)
          .join();
      final KbAskDone done = events.last as KbAskDone;
      expect(done.answer, '根据资料，Q4 市场预算追加 20% [1]。');
      expect(streamed, done.answer);
      expect(done.hits, isNotEmpty);

      expect(engine.chatCalls, 1);
      final List<LlmMessage> messages = engine.lastMessages!;
      expect(messages.length, 2);
      expect(messages[0].role, 'system');
      expect(messages[0].content, contains('参考资料'));
      expect(messages[1].role, 'user');
      expect(messages[1].content, contains('【参考资料】'));
      expect(messages[1].content, contains('[1] 《Q4 预算评审》纪要片段'));
      expect(messages[1].content, contains('【问题】\n市场预算追加了多少？'));
    });

    test('无命中时直接收尾，不调用 LLM（纯停用词查询向量为零）', () async {
      await seedBaseline();
      final _RecordingEngine engine = _RecordingEngine();
      final KbService kb = buildService(engine: engine);
      await kb.syncIndex();

      final List<KbAskEvent> events = await kb.askStream('的了吗呢').toList();
      expect(events.length, 2);
      expect((events.first as KbAskSources).hits, isEmpty);
      final KbAskDone done = events.last as KbAskDone;
      expect(done.answer, isEmpty);
      expect(done.hits, isEmpty);
      expect(engine.chatCalls, 0);
    });

    test('空问题直接失败', () async {
      final KbService kb = buildService();
      final List<KbAskEvent> events = await kb.askStream('   ').toList();
      expect(events.single, isA<KbAskFailed>());
      expect((events.single as KbAskFailed).message, '问题不能为空');
    });

    test('LLM 抛错时以 KbAskFailed 收尾（已产出文本保留）', () async {
      await seedBaseline();
      final _RecordingEngine engine = _RecordingEngine()..throwOnChat = true;
      final KbService kb = buildService(engine: engine);
      await kb.syncIndex();

      final List<KbAskEvent> events = await kb.askStream('市场预算').toList();
      expect(events.first, isA<KbAskSources>());
      expect(events.last, isA<KbAskFailed>());
      expect((events.last as KbAskFailed).message, contains('生成回答失败'));
    });
  });

  group('语义向量与自动降级', () {
    test('语义向量入库并参与混合打分：同义不同词可召回', () async {
      await seedBaseline();
      final _KeywordEmbedding semantic = _KeywordEmbedding();
      final KbService kb = buildService(semanticEmbedding: semantic);

      final KbIndexResult result = await kb.syncIndex();
      expect(result.indexedMeetings, 2);
      expect(result.semanticModel, 'fake-semantic');
      expect(kb.embeddingError, isNull);

      final KbIndexStats stats = await kb.stats();
      expect(stats.semanticModel, 'fake-semantic');
      expect(stats.semanticMeetings, 2);
      expect(stats.vectorCount, stats.chunkCount * 2); // 每块：本地哈希 + 语义

      final List<KbVectorRecord> stored = await KbStore(db).loadAllVectors();
      expect(
        stored.where((KbVectorRecord v) => v.model == 'fake-semantic').length,
        stats.chunkCount,
      );

      // 「花费审批」与纪要中的「预算」无字面重合 → 本地词法分≈0，靠语义分召回。
      final List<KbSearchHit> hits = await kb.search('花费审批', minScore: 0.5);
      expect(hits, isNotEmpty);
      expect(hits.first.chunk.meetingId, 'm1');
      expect(hits.first.semanticScore, closeTo(1.0, 1e-3));
      expect(hits.first.lexicalScore, lessThan(0.5));
      expect(hits.first.score, greaterThan(0.6));
    });

    test('语义嵌入失败时自动降级本地哈希，索引与检索不中断', () async {
      await seedBaseline();
      final KbService kb = buildService(semanticEmbedding: _KeywordEmbedding(fail: true));

      final KbIndexResult result = await kb.syncIndex();
      expect(result.indexedMeetings, 2);
      expect(result.failedMeetings, 0);
      expect(kb.embeddingError, isNotNull);

      final KbIndexStats stats = await kb.stats();
      expect(stats.semanticMeetings, 0);
      expect(stats.vectorCount, stats.chunkCount); // 仅本地哈希

      final List<KbSearchHit> hits = await kb.search('市场预算');
      expect(hits, isNotEmpty);
      expect(hits.first.chunk.meetingId, 'm1');
      expect(hits.first.semanticScore, isNull);
    });

    test('语义模型变更后补建语义向量（旧模型向量被替换）', () async {
      await seedBaseline();
      final KbService kbA = buildService(
        semanticEmbedding: _KeywordEmbedding(model: 'fake-a'),
      );
      await kbA.syncIndex();

      final KbService kbB = buildService(
        semanticEmbedding: _KeywordEmbedding(model: 'fake-b'),
      );
      final KbIndexResult result = await kbB.syncIndex();
      expect(result.indexedMeetings, 2);
      expect(result.skippedMeetings, 0);
      expect(result.semanticModel, 'fake-b');

      final List<KbVectorRecord> stored = await KbStore(db).loadAllVectors();
      final Set<String> models = stored.map((KbVectorRecord v) => v.model).toSet();
      expect(models, <String>{kLocalHashModelId, 'fake-b'});
      final KbIndexStats stats = await kbB.stats();
      expect(stats.semanticMeetings, 2);
      expect(stats.hasPendingWork, isFalse);
    });
  });

  group('buildKbAnswerMessages', () {
    KbSearchHit hit({
      required String id,
      required String meetingId,
      required String title,
      String source = 'minutes',
      required String text,
      double score = 0.5,
    }) {
      return KbSearchHit(
        chunk: KbChunkRecord(
          id: id,
          meetingId: meetingId,
          source: source,
          chunkIndex: 0,
          text: text,
        ),
        meetingTitle: title,
        score: score,
      );
    }

    test('来源按编号排列并标注会议标题与来源类型', () {
      final List<LlmMessage> messages = buildKbAnswerMessages(
        question: '有哪些待办？',
        hits: <KbSearchHit>[
          hit(id: 'a#m0', meetingId: 'a', title: '周会', text: '张三负责联调'),
          hit(
            id: 'b#t0',
            meetingId: 'b',
            title: '客户会',
            source: 'transcript',
            text: '李四：下周回访',
          ),
        ],
      );
      expect(messages.first.role, 'system');
      expect(messages.first.content, kKbAnswerSystemPrompt);
      final String user = messages.last.content;
      expect(user, contains('[1] 《周会》纪要片段：\n张三负责联调'));
      expect(user, contains('[2] 《客户会》逐字稿片段：\n李四：下周回访'));
      expect(user, endsWith('【问题】\n有哪些待办？'));
    });

    test('超长片段裁剪到 900 字并加省略号', () {
      final List<LlmMessage> messages = buildKbAnswerMessages(
        question: '总结',
        hits: <KbSearchHit>[
          hit(id: 'a#m0', meetingId: 'a', title: '长会', text: '长' * 2000),
        ],
      );
      final String user = messages.last.content;
      expect(user, contains('${'长' * 900}…'));
      expect(user.contains('长' * 901), isFalse);
    });

    test('上下文预算耗尽时截断后续来源（至少保留第一条）', () {
      final List<LlmMessage> messages = buildKbAnswerMessages(
        question: '总结',
        hits: <KbSearchHit>[
          hit(id: 'a#m0', meetingId: 'a', title: '第一场', text: '甲' * 500),
          hit(id: 'b#m0', meetingId: 'b', title: '第二场', text: '乙' * 500),
        ],
        maxContextChars: 100,
      );
      final String user = messages.last.content;
      expect(user, contains('《第一场》'));
      expect(user, isNot(contains('《第二场》')));
    });
  });
}
