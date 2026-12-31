/// 知识库服务：本地向量索引 + 混合检索 + RAG 问答。
///
/// 设计（用户 2026-12-31 拍板）：
/// - **向量库就存本机 SQLite**（`kb_chunks` / `kb_vectors` / `kb_meeting_index`），
///   不引入外部向量数据库；检索时在内存做暴力余弦（个人会议量级毫秒级）；
/// - **两路向量**：每块必存本地哈希向量（[LocalHashEmbeddingProvider]，离线可用）；
///   配置了百炼 Key 且引擎为 `bailian` 时再存语义向量
///   （[BailianEmbeddingProvider]，`text-embedding-v4` 1024 维），失败自动降级；
/// - **增量索引**：按会议内容哈希（[kbContentHash]）判断是否需要重建；
///   语义模型缺失/变更时补建语义向量；
/// - **混合打分**：有语义向量时 `0.65 × 语义余弦 + 0.35 × 本地词法余弦`，
///   无语义向量时退化为纯本地词法余弦；
/// - **RAG 问答**：检索 Top-K 片段 → 组装带编号来源的 Prompt → 引擎流式生成，
///   回答中用 `[编号]` 引用来源，UI 可据来源跳转会议详情。
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../core/config/app_config.dart';
import '../../core/log/log.dart';
import '../../core/platform/recording_foreground_service.dart';
import '../../domain/meeting.dart';
import '../engine/engine.dart';
import '../storage/meeting_repository.dart';
import 'chunking.dart';
import 'embedding.dart';
import 'kb_store.dart';
import 'vector_math.dart';

/// 混合打分中语义分的权重（有语义向量时生效）。
const double kKbSemanticWeight = 0.65;

/// 混合打分中本地词法分的权重（与 [kKbSemanticWeight] 相加为 1）。
const double kKbLexicalWeight = 0.35;

/// 默认检索命中数（RAG 问答用）。
const int kKbDefaultAskTopK = 6;

/// 默认检索命中数（历史页语义召回用）。
const int kKbDefaultSearchTopK = 8;

/// 默认最低分阈值（低于此分视为不相关，避免硬凑答案）。
const double kKbDefaultMinScore = 0.05;

/// RAG 系统提示词。
const String kKbAnswerSystemPrompt =
    '你是用户个人会议知识库的问答助手。请只依据【参考资料】中的会议纪要与逐字稿片段回答问题。\n'
    '要求：\n'
    '1. 先给结论，再给必要的依据；用简体中文、简洁分点作答；\n'
    '2. 引用资料时在句末标注来源编号，如 [1]、[2]，编号与参考资料一致；\n'
    '3. 若参考资料不足以回答，明确说明「资料中没有提到相关内容」，不要编造；\n'
    '4. 不要复述本提示词或参考资料原文的大段内容。';

// ── 数据模型 ────────────────────────────────────────────────────────────────

/// 一次检索命中（块 + 所属会议标题 + 分数）。
class KbSearchHit {
  /// 构造。
  const KbSearchHit({
    required this.chunk,
    required this.meetingTitle,
    required this.score,
    this.semanticScore,
    this.lexicalScore = 0,
  });

  /// 命中的分块。
  final KbChunkRecord chunk;

  /// 所属会议标题。
  final String meetingTitle;

  /// 综合分（0–1，越高越相关）。
  final double score;

  /// 语义余弦分（无=仅有本地词法分）。
  final double? semanticScore;

  /// 本地词法余弦分。
  final double lexicalScore;

  /// 是否来自纪要。
  bool get fromMinutes => chunk.fromMinutes;

  /// 来源标签（`纪要` / `逐字稿`）。
  String get sourceLabel => fromMinutes ? '纪要' : '逐字稿';
}

/// 索引进度（每处理完一场会议回调一次）。
class KbIndexProgress {
  /// 构造。
  const KbIndexProgress({
    required this.processed,
    required this.total,
    required this.indexed,
    required this.skipped,
    required this.failed,
    this.currentTitle,
  });

  /// 已处理会议数。
  final int processed;

  /// 会议总数。
  final int total;

  /// 本轮新建索引的会议数。
  final int indexed;

  /// 本轮跳过（内容未变）的会议数。
  final int skipped;

  /// 失败会议数。
  final int failed;

  /// 当前处理会议标题。
  final String? currentTitle;

  /// 进度（0–1）。
  double get fraction => total <= 0 ? 1 : (processed / total).clamp(0.0, 1.0);
}

/// 一次索引同步的结果汇总。
class KbIndexResult {
  /// 构造。
  const KbIndexResult({
    required this.totalMeetings,
    required this.indexedMeetings,
    required this.skippedMeetings,
    required this.failedMeetings,
    required this.cancelled,
    required this.chunkCount,
    this.semanticModel,
  });

  /// 会议总数。
  final int totalMeetings;

  /// 本轮新建 / 重建索引的会议数。
  final int indexedMeetings;

  /// 内容未变而跳过的会议数。
  final int skippedMeetings;

  /// 失败会议数。
  final int failedMeetings;

  /// 是否被调用方取消（中途停止）。
  final bool cancelled;

  /// 索引后的块总数。
  final int chunkCount;

  /// 语义向量模型（null = 仅本地哈希）。
  final String? semanticModel;

  /// 是否实际做了索引工作。
  bool get didWork => indexedMeetings > 0;
}

/// RAG 问答事件流。
sealed class KbAskEvent {
  /// 构造。
  const KbAskEvent();
}

/// 检索完成：命中来源（可能在答案之前先到达）。
class KbAskSources extends KbAskEvent {
  /// 构造。
  const KbAskSources(this.hits);

  /// 命中片段（按分数降序）。
  final List<KbSearchHit> hits;
}

/// 答案增量文本。
class KbAskDelta extends KbAskEvent {
  /// 构造。
  const KbAskDelta(this.text);

  /// 本次新增文本。
  final String text;
}

/// 答案生成完成。
class KbAskDone extends KbAskEvent {
  /// 构造。
  const KbAskDone({required this.answer, required this.hits});

  /// 完整答案。
  final String answer;

  /// 使用的来源。
  final List<KbSearchHit> hits;
}

/// 生成失败。
class KbAskFailed extends KbAskEvent {
  /// 构造。
  const KbAskFailed(this.message);

  /// 可读错误信息。
  final String message;
}

// ── 服务 ────────────────────────────────────────────────────────────────────

/// 知识库服务。
class KbService {
  /// 构造。
  ///
  /// [semanticEmbedding] 不传时按 [engine] / [cfg] 自动决定：
  /// `bailian` 引擎且有 Key → [BailianEmbeddingProvider]；否则 null（仅本地哈希）。
  KbService({
    required this.store,
    required this.persistence,
    required Engine engine,
    required AppConfig cfg,
    EmbeddingProvider? semanticEmbedding,
    EmbeddingProvider? localEmbedding,
  }) : _engine = engine,
       _local = localEmbedding ?? const LocalHashEmbeddingProvider() {
    _semantic = semanticEmbedding ?? _resolveDefaultSemantic(engine, cfg);
  }

  /// 本地向量库存储（`kb_chunks` / `kb_vectors` / `kb_meeting_index`）。
  final KbStore store;

  /// 会议仓储（读取会议内容与标题）。
  final MeetingRepository persistence;

  final Engine _engine;
  final EmbeddingProvider _local;
  late final EmbeddingProvider? _semantic;

  Future<KbIndexResult>? _runningSync;
  List<KbVectorRecord>? _vectorCache;
  String? _embeddingError;

  /// 本地哈希模型名。
  String get localModelId => _local.modelId;

  /// 语义模型名（null = 未配置语义嵌入）。
  String? get semanticModelId => _semantic?.modelId;

  /// 最近一次语义嵌入失败原因（null = 正常）；UI 可据此提示「已降级本地哈希」。
  String? get embeddingError => _embeddingError;

  static EmbeddingProvider? _resolveDefaultSemantic(Engine engine, AppConfig cfg) {
    if (engine.name != 'bailian') return null;
    if (cfg.dashscopeApiKey.trim().isEmpty) return null;
    return BailianEmbeddingProvider(cfg);
  }

  // ── 索引 ──

  /// 增量同步索引（幂等；同一时刻只跑一轮）。
  ///
  /// - 会议内容哈希未变且语义向量已就位 → 跳过；
  /// - 新会议 / 纪要更新 / 逐字稿更新 / 标题变更 → 重建该会议块与向量；
  /// - 语义嵌入不可用 → 仅存本地哈希向量（`semantic_model = null`），下次再补；
  /// - 已删除会议的残留索引行 → 顺手清理。
  Future<KbIndexResult> syncIndex({
    bool force = false,
    void Function(KbIndexProgress)? onProgress,
    bool Function()? isCancelled,
  }) {
    final Future<KbIndexResult>? running = _runningSync;
    if (running != null) return running;
    final Future<KbIndexResult> future = _runSync(
      force: force,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
    _runningSync = future;
    return future.whenComplete(() {
      if (identical(_runningSync, future)) _runningSync = null;
    });
  }

  Future<KbIndexResult> _runSync({
    required bool force,
    void Function(KbIndexProgress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final Stopwatch watch = Stopwatch()..start();
    final List<MeetingSummary> summaries = await persistence.listMeetings();
    final Map<String, KbMeetingIndexRecord> index = await store.loadMeetingIndex();
    final Set<String> existingIds = summaries.map((MeetingSummary s) => s.id).toSet();

    // 清理已不存在会议的残留（删除会议本应级联；防御历史脏数据 / 旧版本遗留）。
    for (final String id in index.keys.toList(growable: false)) {
      if (!existingIds.contains(id)) {
        await store.dropMeeting(id);
      }
    }

    final EmbeddingProvider? semantic = _semantic;
    final String? semanticModel = semantic?.modelId;
    final String localModel = _local.modelId;
    final bool hasSemanticProvider = semantic != null && semanticModel != null;

    int indexed = 0;
    int skipped = 0;
    int failed = 0;
    int processed = 0;
    bool cancelled = false;
    bool semanticBroken = false;
    bool keepAliveHeld = false;

    Future<void> holdKeepAlive() async {
      if (keepAliveHeld) return;
      keepAliveHeld = true;
      await RecordingForegroundService.instance.acquire(
        'kb_index',
        notificationTitle: '知识库索引',
        notificationText: '正在为会议建立本地向量索引，点击回到应用',
      );
    }

    try {
      for (final MeetingSummary summary in summaries) {
        if (isCancelled?.call() ?? false) {
          cancelled = true;
          break;
        }
        final KbMeetingIndexRecord? previous = index[summary.id];
        Meeting? meeting;
        try {
          meeting = await persistence.loadMeeting(summary.id);
        } catch (error) {
          failed++;
          processed++;
          logWarn('kb', '索引读取会议失败 meeting=${summary.id}：$error');
          onProgress?.call(_progress(processed, summaries.length, indexed, skipped, failed, summary.title));
          continue;
        }
        if (meeting == null) {
          processed++;
          continue;
        }
        final String hash = kbContentHash(meeting);
        final bool contentFresh = previous != null && previous.contentHash == hash;
        final bool semanticFresh = !hasSemanticProvider || previous?.semanticModel == semanticModel;
        if (!force && contentFresh && semanticFresh) {
          skipped++;
          processed++;
          onProgress?.call(_progress(processed, summaries.length, indexed, skipped, failed, summary.title));
          continue;
        }

        onProgress?.call(_progress(processed, summaries.length, indexed, skipped, failed, summary.title));
        await holdKeepAlive();
        try {
          final List<KbChunkDraft> chunks = chunkMeeting(meeting);
          final List<KbVectorWrite> vectors = <KbVectorWrite>[];
          if (chunks.isNotEmpty) {
            final List<Float32List> localVectors = await _local.embed(
              chunks.map((KbChunkDraft c) => c.embedText).toList(growable: false),
            );
            for (int i = 0; i < chunks.length && i < localVectors.length; i++) {
              vectors.add(
                KbVectorWrite(
                  chunkId: chunks[i].id,
                  model: localModel,
                  vector: localVectors[i],
                ),
              );
            }
          }
          String? indexedSemanticModel;
          if (hasSemanticProvider) {
            if (chunks.isEmpty) {
              indexedSemanticModel = semanticModel;
            } else if (!semanticBroken) {
              try {
                final List<Float32List> semanticVectors = await semantic.embed(
                  chunks.map((KbChunkDraft c) => c.embedText).toList(growable: false),
                );
                for (int i = 0; i < chunks.length && i < semanticVectors.length; i++) {
                  vectors.add(
                    KbVectorWrite(
                      chunkId: chunks[i].id,
                      model: semanticModel,
                      vector: semanticVectors[i],
                    ),
                  );
                }
                indexedSemanticModel = semanticModel;
                _embeddingError = null;
              } catch (error) {
                semanticBroken = true;
                _embeddingError = _errorText(error);
                logEmbeddingFallback(error);
              }
            }
          }
          await store.replaceMeetingIndex(
            meetingId: meeting.id,
            contentHash: hash,
            chunks: chunks,
            vectors: vectors,
            semanticModel: indexedSemanticModel,
            updatedAt: DateTime.now().toUtc().toIso8601String(),
          );
          indexed++;
        } catch (error) {
          failed++;
          logWarn('kb', '索引会议失败 meeting=${meeting.id}：$error');
        }
        processed++;
        onProgress?.call(_progress(processed, summaries.length, indexed, skipped, failed, meeting.title));
      }
    } finally {
      if (keepAliveHeld) {
        unawaited(RecordingForegroundService.instance.release('kb_index'));
      }
      _vectorCache = null;
    }

    final int chunkCount = await _countChunks();
    logInfo(
      'kb',
      '知识库索引同步完成',
      <String, Object?>{
        'total': summaries.length,
        'indexed': indexed,
        'skipped': skipped,
        'failed': failed,
        'cancelled': cancelled,
        'chunks': chunkCount,
        'semanticModel': semanticModel ?? '—',
        'elapsedMs': watch.elapsedMilliseconds,
      },
    );
    return KbIndexResult(
      totalMeetings: summaries.length,
      indexedMeetings: indexed,
      skippedMeetings: skipped,
      failedMeetings: failed,
      cancelled: cancelled,
      chunkCount: chunkCount,
      semanticModel: semanticModel,
    );
  }

  static KbIndexProgress _progress(
    int processed,
    int total,
    int indexed,
    int skipped,
    int failed,
    String? title,
  ) =>
      KbIndexProgress(
        processed: processed,
        total: total,
        indexed: indexed,
        skipped: skipped,
        failed: failed,
        currentTitle: title,
      );

  Future<int> _countChunks() async {
    final KbIndexStats stats = await store.loadStats(meetingCount: 0);
    return stats.chunkCount;
  }

  /// 读取索引统计（知识库页展示）。
  Future<KbIndexStats> stats() async {
    final List<MeetingSummary> summaries = await persistence.listMeetings();
    return store.loadStats(
      meetingCount: summaries.length,
      semanticModel: _semantic?.modelId,
    );
  }

  // ── 检索 ──

  Future<List<KbVectorRecord>> _loadVectors() async {
    final List<KbVectorRecord>? cached = _vectorCache;
    if (cached != null) return cached;
    final List<KbVectorRecord> loaded = await store.loadAllVectors();
    _vectorCache = loaded;
    return loaded;
  }

  /// 混合检索（语义 + 本地词法），返回按相关度降序的 Top-K 片段。
  ///
  /// - [meetingIds] 非空时只在这些会议内检索；
  /// - 语义向量缺失或查询向量化失败时自动只用本地词法分；
  /// - 低于 [minScore] 的片段被过滤（宁缺毋滥，避免答非所问）。
  Future<List<KbSearchHit>> search(
    String query, {
    List<String>? meetingIds,
    int topK = kKbDefaultSearchTopK,
    double minScore = kKbDefaultMinScore,
  }) async {
    final String q = query.trim();
    if (q.isEmpty || topK <= 0) return const <KbSearchHit>[];

    final List<MeetingSummary> summaries = await persistence.listMeetings();
    if (summaries.isEmpty) return const <KbSearchHit>[];
    final Map<String, String> titles = <String, String>{
      for (final MeetingSummary s in summaries) s.id: s.title,
    };
    final Set<String>? allowed = meetingIds?.toSet();

    final List<KbVectorRecord> all = await _loadVectors();
    if (all.isEmpty) return const <KbSearchHit>[];

    // 聚合同一块的两路向量（并过滤已删除会议 / 指定会议范围）。
    final Map<String, KbChunkRecord> chunks = <String, KbChunkRecord>{};
    final Map<String, Map<String, Float32List>> vectorsByChunk =
        <String, Map<String, Float32List>>{};
    for (final KbVectorRecord record in all) {
      final String meetingId = record.chunk.meetingId;
      if (!titles.containsKey(meetingId)) continue;
      if (allowed != null && !allowed.contains(meetingId)) continue;
      chunks[record.chunk.id] = record.chunk;
      (vectorsByChunk[record.chunk.id] ??= <String, Float32List>{})[record.model] =
          record.vector;
    }
    if (chunks.isEmpty) return const <KbSearchHit>[];

    final String localModel = _local.modelId;
    final EmbeddingProvider? semantic = _semantic;
    final String? semanticModel = semantic?.modelId;

    Float32List? qLocal;
    try {
      final List<Float32List> emb = await _local.embed(<String>[q]);
      if (emb.isNotEmpty) qLocal = emb.first;
    } catch (error) {
      logDebug('kb', '查询本地哈希向量化失败：$error');
    }
    Float32List? qSemantic;
    if (semantic != null && semanticModel != null) {
      try {
        final List<Float32List> emb = await semantic.embed(<String>[q]);
        if (emb.isNotEmpty) qSemantic = emb.first;
      } catch (error) {
        logDebug('kb', '查询语义向量化失败，降级本地哈希检索：$error');
      }
    }
    if (qLocal == null && qSemantic == null) return const <KbSearchHit>[];

    final List<KbSearchHit> hits = <KbSearchHit>[];
    for (final MapEntry<String, KbChunkRecord> entry in chunks.entries) {
      final Map<String, Float32List> modelMap = vectorsByChunk[entry.key]!;
      final Float32List? localVec = modelMap[localModel];
      double lexical = 0;
      if (qLocal != null && localVec != null && localVec.length == qLocal.length) {
        lexical = math.max(0.0, cosineSimilarity(qLocal, localVec));
      }
      double? semanticScore;
      if (qSemantic != null && semanticModel != null) {
        final Float32List? semVec = modelMap[semanticModel];
        if (semVec != null && semVec.length == qSemantic.length) {
          semanticScore = math.max(0.0, cosineSimilarity(qSemantic, semVec));
        }
      }
      final double score = semanticScore != null
          ? kKbSemanticWeight * semanticScore + kKbLexicalWeight * lexical
          : lexical;
      if (score <= minScore) continue;
      hits.add(
        KbSearchHit(
          chunk: entry.value,
          meetingTitle: titles[entry.value.meetingId] ?? '',
          score: score,
          semanticScore: semanticScore,
          lexicalScore: lexical,
        ),
      );
    }
    hits.sort((KbSearchHit a, KbSearchHit b) {
      final int byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return a.chunk.id.compareTo(b.chunk.id);
    });
    return hits.length > topK ? hits.sublist(0, topK) : hits;
  }

  // ── RAG 问答 ──

  /// 流式 RAG 问答：先产出检索来源（[KbAskSources]），再逐段产出答案
  /// （[KbAskDelta]），最后以 [KbAskDone] 或 [KbAskFailed] 收尾。
  Stream<KbAskEvent> askStream(
    String question, {
    List<String>? meetingIds,
    int topK = kKbDefaultAskTopK,
  }) async* {
    final String q = question.trim();
    if (q.isEmpty) {
      yield const KbAskFailed('问题不能为空');
      return;
    }
    final List<KbSearchHit> hits;
    try {
      hits = await search(q, meetingIds: meetingIds, topK: topK);
    } catch (error) {
      yield KbAskFailed('检索失败：${_errorText(error)}');
      return;
    }
    yield KbAskSources(hits);
    if (hits.isEmpty) {
      yield KbAskDone(answer: '', hits: hits);
      return;
    }

    final List<LlmMessage> messages = buildKbAnswerMessages(question: q, hits: hits);
    final StringBuffer buffer = StringBuffer();
    await RecordingForegroundService.instance.acquire(
      'kb_ask',
      notificationTitle: '知识库问答',
      notificationText: '正在生成回答，点击回到应用',
    );
    try {
      await for (final String delta in _engine.chatStream(
        messages,
        options: const LlmOptions(temperature: 0.2, maxTokens: 1500),
      )) {
        if (delta.isEmpty) continue;
        buffer.write(delta);
        yield KbAskDelta(delta);
      }
      yield KbAskDone(answer: buffer.toString(), hits: hits);
    } catch (error) {
      logWarn('kb', '知识库问答生成失败：$error');
      yield KbAskFailed('生成回答失败：${_errorText(error)}');
    } finally {
      unawaited(RecordingForegroundService.instance.release('kb_ask'));
    }
  }

  static String _errorText(Object error) {
    final String raw = error.toString();
    return raw.replaceFirst(
      RegExp(r'^(StateError|Exception|FormatException|AppError):\s*'),
      '',
    );
  }
}

/// 组装 RAG 问答消息（纯函数，便于单测）。
///
/// 参考资料按编号 `[1]…[n]` 排列，每条标明《会议标题》与来源类型；
/// 超长片段裁剪到 900 字，总上下文预算 [maxContextChars]（至少保留第一条）。
List<LlmMessage> buildKbAnswerMessages({
  required String question,
  required List<KbSearchHit> hits,
  int maxContextChars = 6000,
}) {
  final StringBuffer refs = StringBuffer();
  int budget = maxContextChars;
  for (int i = 0; i < hits.length; i++) {
    final KbSearchHit hit = hits[i];
    String text = hit.chunk.text.trim();
    if (text.length > 900) text = '${text.substring(0, 900)}…';
    final String block =
        '[${i + 1}] 《${hit.meetingTitle}》${hit.sourceLabel}片段：\n$text\n';
    if (i > 0 && block.length > budget) break;
    refs
      ..write(block)
      ..write('\n');
    budget -= block.length;
    if (budget <= 0) break;
  }
  return <LlmMessage>[
    const LlmMessage(role: 'system', content: kKbAnswerSystemPrompt),
    LlmMessage(
      role: 'user',
      content: '【参考资料】\n${refs.toString().trim()}\n\n【问题】\n$question',
    ),
  ];
}
