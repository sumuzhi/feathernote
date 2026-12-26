/// 纪要模型选择：百炼模型列表解析/过滤、模型选择持久化、生成落库单测。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:smart_minutes_flutter/backend/engine/bailian/model_catalog.dart';
import 'package:smart_minutes_flutter/backend/engine/engine.dart';
import 'package:smart_minutes_flutter/backend/services/llm_model_store.dart';
import 'package:smart_minutes_flutter/backend/services/minutes_service.dart';
import 'package:smart_minutes_flutter/backend/services/prompts.dart';
import 'package:smart_minutes_flutter/backend/storage/meeting_repository.dart';
import 'package:smart_minutes_flutter/core/config/app_config.dart';
import 'package:smart_minutes_flutter/domain/enums.dart';
import 'package:smart_minutes_flutter/domain/meeting.dart';
import 'package:smart_minutes_flutter/domain/segment.dart';
import 'package:smart_minutes_flutter/domain/speaker.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationDocumentsPath() async => basePath;
}

class _FakeRepo implements MeetingRepository {
  final Map<String, Meeting> saved = <String, Meeting>{};
  String? lastModel;
  String? lastPrompt;

  @override
  Future<Meeting?> loadMeeting(String id) async => saved[id];

  @override
  Future<void> saveMeeting(Meeting meeting) async {
    saved[meeting.id] = meeting;
  }

  @override
  Future<void> updateMinutes(
    String id, {
    String? minutesMd,
    String? minutesPrompt,
    String? minutesModel,
    MeetingStatus? status,
    bool? minutesPartial,
    String? minutesError,
    bool clearMinutesError = false,
  }) async {
    lastModel = minutesModel;
    lastPrompt = minutesPrompt;
    final Meeting? m = saved[id];
    if (m == null) return;
    saved[id] = m.copyWith(
      minutesMd: minutesMd,
      minutesPrompt: minutesPrompt,
      minutesModel: minutesModel,
      status: status,
      minutesPartial: minutesPartial,
      minutesError: minutesError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeEngine implements Engine {
  String? model;
  final List<String> emitted = <String>[];

  @override
  String get name => 'fake';

  @override
  Stream<String> chatStream(List<LlmMessage> messages, {LlmOptions? options}) async* {
    model = options?.model;
    yield '# 纪要';
    yield '正文内容';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Meeting _meeting() => Meeting(
      id: 'm1',
      title: '测试会议',
      createdAt: DateTime(2026, 12, 26, 10),
      durationMs: 60000,
      sampleRate: 16000,
      speakerCount: 1,
      status: MeetingStatus.stopped,
      source: MeetingSource.microphone,
      finalizeStatus: FinalizeStatus.done,
      transcriptSource: TranscriptSource.realtime,
      audioStatus: AudioStatus.done,
      audioBytes: 1024,
      minutesPartial: false,
      segments: <TranscriptSegment>[
        TranscriptSegment(
          meetingId: 'm1',
          segmentId: 'seg_0',
          ordinal: 0,
          speakerId: 'spk_1',
          text: '今天讨论纪要模型切换',
          startTime: 0,
          endTime: 3000,
          confidence: 0.9,
          seqStart: 0,
          seqEnd: 10,
        ),
      ],
      speakers: const <Speaker>[],
    );

void main() {
  group('百炼模型列表解析 / 过滤', () {
    test('解析 OpenAI 兼容 /models 响应并过滤非对话模型', () {
      final List<String> ids = parseModelIdsFromResponse(<String, dynamic>{
        'object': 'list',
        'data': <dynamic>[
          <String, dynamic>{'id': 'deepseek-v4.1-flash'},
          <String, dynamic>{'id': 'qwen3.7-plus'},
          <String, dynamic>{'id': 'qwen3.8-max'},
          <String, dynamic>{'id': 'qwen-image-3.0'},
          <String, dynamic>{'id': 'qwen-audio-3.0-asr-flash'},
          <String, dynamic>{'id': 'qwen3-tts-flash'},
          <String, dynamic>{'id': 'qwen3.7-text-embedding'},
          <String, dynamic>{'id': 'kimi/kimi-k3'},
          <String, dynamic>{'id': 'qwen3.7-plus'},
          <String, dynamic>{'id': ''},
        ],
      });
      final List<String> filtered = filterChatModelIds(ids);
      expect(filtered, <String>['qwen3.7-plus', 'qwen3.8-max', 'deepseek-v4.1-flash']);
    });

    test('异常响应返回空列表', () {
      expect(parseModelIdsFromResponse(null), isEmpty);
      expect(parseModelIdsFromResponse(<String, dynamic>{'data': 'x'}), isEmpty);
    });
  });

  group('模型选择持久化', () {
    late Directory tmp;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('sm_llm_model_test');
      PathProviderPlatform.instance = _FakePathProvider(tmp.path);
    });
    tearDown(() {
      tmp.deleteSync(recursive: true);
    });

    test('未选择返回 null；保存后可读回', () async {
      expect(await loadSelectedLlmModel(), isNull);
      await saveSelectedLlmModel('qwen3.8-max');
      expect(await loadSelectedLlmModel(), 'qwen3.8-max');
    });
  });

  group('MinutesService 使用所选模型并落库', () {
    late Directory tmp;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('sm_llm_gen_test');
      PathProviderPlatform.instance = _FakePathProvider(tmp.path);
      setMinutesTemplateForTesting('{{meeting_content}}');
    });
    tearDown(() {
      clearMinutesTemplateCache();
      tmp.deleteSync(recursive: true);
    });

    test('切换后生成使用所选模型，并随纪要写入 minutes_model', () async {
      await saveSelectedLlmModel('qwen3.8-max');
      final _FakeRepo repo = _FakeRepo();
      final Meeting meeting = _meeting();
      await repo.saveMeeting(meeting);
      final _FakeEngine engine = _FakeEngine();
      final MinutesService service = MinutesService(
        engine: engine,
        persistence: repo,
        cfg: AppConfig.defaults(),
      );
      final String md = await service.generate('m1');
      expect(md, '# 纪要正文内容');
      expect(engine.model, 'qwen3.8-max');
      expect(repo.lastModel, 'qwen3.8-max');
      expect(repo.saved['m1']!.minutesModel, 'qwen3.8-max');
    });
  });
}
