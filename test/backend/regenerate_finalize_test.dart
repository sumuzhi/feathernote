/// `TranscriptionService.regenerateFinalize` 回归：「终稿处理中」卡死的逃生门。
///
/// 固化四个行为：
/// 1. pending（卡死）+ 归档在 → 重新提交（引擎被调用一次），状态回 `pending`；
/// 2. 状态为 done/none → 拒绝且**不**触碰引擎（与 retry 的 failed 门槛互补）；
/// 3. `audioKey` 缺失 / 归档丢失 → 同步抛错且不触碰引擎；
/// 4. poller 有在途链路时 → 先 abandon 再重启，保证「重新生成」真实生效
///    （绕过 start 的并发幂等守卫），第二条链路能推进到终态。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/backend/engine/engine.dart';
import 'package:smart_minutes_flutter/backend/services/finalize_poller.dart';
import 'package:smart_minutes_flutter/backend/services/session_store.dart';
import 'package:smart_minutes_flutter/backend/services/transcription_service.dart';
import 'package:smart_minutes_flutter/backend/storage/audio_archive.dart';
import 'package:smart_minutes_flutter/backend/storage/meeting_repository.dart';
import 'package:smart_minutes_flutter/core/config/app_config.dart';
import 'package:smart_minutes_flutter/core/error/app_error.dart';
import 'package:smart_minutes_flutter/domain/enums.dart';
import 'package:smart_minutes_flutter/domain/meeting.dart';
import 'package:smart_minutes_flutter/domain/segment.dart';
import 'package:smart_minutes_flutter/domain/speaker.dart';

/// 让 poller 的后台 Future 收敛。
Future<void> _settle() async {
  for (int i = 0; i < 10; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Meeting _meeting(
  String id, {
  FinalizeStatus finalize = FinalizeStatus.pending,
  String? audioKey = 'm1',
  String? minutesMd,
  bool minutesPartial = false,
}) => Meeting(
  id: id,
  title: '重新生成测试会议',
  createdAt: DateTime(2026, 12, 25, 10),
  durationMs: 3000,
  sampleRate: 16000,
  speakerCount: 1,
  status: MeetingStatus.stopped,
  source: MeetingSource.microphone,
  finalizeStatus: finalize,
  transcriptSource: TranscriptSource.realtime,
  audioStatus: audioKey == null ? AudioStatus.none : AudioStatus.done,
  audioKey: audioKey,
  audioBytes: 1024,
  minutesMd: minutesMd,
  minutesPartial: minutesPartial,
  segments: const <TranscriptSegment>[],
  speakers: const <Speaker>[],
);

TranscriptSegment _seg(String id) => TranscriptSegment(
  meetingId: 'm1',
  segmentId: id,
  ordinal: 0,
  speakerId: 'spk_1',
  text: '终稿句子',
  startTime: 0,
  endTime: 1000,
  confidence: 0.9,
  seqStart: 0,
  seqEnd: 49,
);

class _Repo implements MeetingRepository {
  final Map<String, Meeting> saved = <String, Meeting>{};

  @override
  Future<void> saveMeeting(Meeting meeting) async => saved[meeting.id] = meeting;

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
  }) async {}

  @override
  Future<Meeting?> loadMeeting(String id) async => saved[id];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Archive implements AudioArchive {
  /// 非 null 时 [localPath] 返回该已存在文件；null 时抛错（模拟归档丢失）。
  String? existingPath;

  @override
  String get mode => 'local';

  @override
  Future<String> put(String meetingId, List<int> wav) async => meetingId;

  @override
  Future<String> putFile(String meetingId, String srcPath) async => meetingId;

  @override
  Future<String> putFileAs(String key, String srcPath) async => key;

  @override
  Future<String> pathForKey(String key) async => key;

  @override
  Future<Uint8List?> get(String key) async => null;

  @override
  Future<String> localPath(String key) async {
    final String? path = existingPath;
    if (path == null) {
      throw StateError('归档条目不存在：$key');
    }
    return path;
  }

  @override
  Future<void> remove(String key) async {}
}

/// 假引擎：统计 filetrans 提交次数；waitFiletrans 可用 gate 挂起模拟「在途」。
class _Engine implements Engine {
  int submitCalls = 0;
  Object? submitError;

  /// 非 null 时 waitFiletrans 挂在该 future 上（模拟轮询进行中）；
  /// null 时立即返回成功空结果。
  Future<FiletransResult>? waitGate;

  /// 按提交顺序匹配的轮询闸门（用于「旧链路 + 新链路」并行场景）。
  final List<Completer<FiletransResult>> gateQueue =
      <Completer<FiletransResult>>[];

  @override
  Future<String> submitFiletrans({
    required String wavPathOrUrl,
    bool diarization = true,
  }) async {
    submitCalls++;
    final Object? error = submitError;
    if (error != null) throw error;
    return 'task-$submitCalls';
  }

  @override
  Future<FiletransResult> waitFiletrans(String taskId, {Duration? interval}) async {
    if (gateQueue.isNotEmpty) return gateQueue.removeAt(0).future;
    final Future<FiletransResult>? gate = waitGate;
    if (gate != null) return gate;
    return const FiletransResult(status: 'SUCCEEDED', segments: <TranscriptSegment>[]);
  }

  @override
  String get name => 'fake';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const MethodChannel pathProvider = MethodChannel(
    'plugins.flutter.io/path_provider',
  );

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (MethodCall call) async {
          if (call.method == 'getTemporaryDirectory' ||
              call.method == 'getApplicationSupportDirectory' ||
              call.method == 'getApplicationDocumentsDirectory') {
            return Directory.systemTemp.createTempSync('sm_regenerate_').path;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
  });

  TranscriptionService boot(
    _Repo repo,
    _Archive archive,
    _Engine engine, {
    void Function(String meetingId)? onAutoMinutes,
  }) {
    final SessionStore store = SessionStore();
    final AppConfig cfg = AppConfig.defaults();
    final TranscriptionService svc = TranscriptionService(
      engine: engine,
      sessionStore: store,
      persistence: repo,
      archive: archive,
      cfg: cfg,
    );
    final FinalizePoller poller = FinalizePoller(
      engine: engine,
      persistence: repo,
      cfg: cfg,
    )..onAutoMinutes = onAutoMinutes;
    svc.attachFinalizePoller(poller);
    return svc;
  }

  Future<(TranscriptionService, File)> bootWithWav(
    _Repo repo,
    _Archive archive,
    _Engine engine, {
    void Function(String meetingId)? onAutoMinutes,
  }) async {
    final File wav = File(
      '${Directory.systemTemp.createTempSync('sm_regenerate_wav_').path}/m1.wav',
    )..writeAsBytesSync(List<int>.filled(64, 1));
    archive.existingPath = wav.path;
    return (boot(repo, archive, engine, onAutoMinutes: onAutoMinutes), wav);
  }

  test('卡死 pending：重新生成真实重新提交；受理回 pending，完成后落 done', () async {
    final _Repo repo = _Repo();
    final _Archive archive = _Archive();
    final _Engine engine = _Engine();
    final (TranscriptionService svc, _) = await bootWithWav(repo, archive, engine);
    repo.saved['m1'] = _meeting('m1');

    // 挂住轮询，使受理后的「处理中」状态可观测。
    final Completer<FiletransResult> gate = Completer<FiletransResult>();
    engine.waitGate = gate.future;

    await svc.regenerateFinalize('m1');
    await _settle();

    expect(engine.submitCalls, 1, reason: '重新生成必须真正重新提交');
    final Meeting m = repo.saved['m1']!;
    expect(m.finalizeStatus, FinalizeStatus.pending, reason: '受理后回到处理中');
    expect(m.finalizeError, isNull, reason: '旧错误被清空');

    gate.complete(const FiletransResult(
      status: 'SUCCEEDED',
      segments: <TranscriptSegment>[],
    ));
    await _settle();
    expect(repo.saved['m1']!.finalizeStatus, FinalizeStatus.done,
        reason: '链路正常推进到终态');
  });

  test('前置：done 状态拒绝且不触碰引擎', () async {
    final _Repo repo = _Repo();
    final _Archive archive = _Archive()..existingPath = '/tmp/x.wav';
    final _Engine engine = _Engine();
    final TranscriptionService svc = boot(repo, archive, engine);
    repo.saved['m1'] = _meeting('m1', finalize: FinalizeStatus.done);

    await expectLater(svc.regenerateFinalize('m1'), throwsA(isA<AppError>()));
    expect(engine.submitCalls, 0);
  });

  test('前置：audioKey 缺失拒绝且不触碰引擎', () async {
    final _Repo repo = _Repo();
    final _Archive archive = _Archive()..existingPath = '/tmp/x.wav';
    final _Engine engine = _Engine();
    final TranscriptionService svc = boot(repo, archive, engine);
    repo.saved['m1'] = _meeting('m1', audioKey: null);

    await expectLater(svc.regenerateFinalize('m1'), throwsA(isA<AppError>()));
    expect(engine.submitCalls, 0);
  });

  test('前置：归档文件丢失 → 同步抛错且不触发链路', () async {
    final _Repo repo = _Repo();
    final _Archive archive = _Archive()..existingPath = null;
    final _Engine engine = _Engine();
    final TranscriptionService svc = boot(repo, archive, engine);
    repo.saved['m1'] = _meeting('m1');

    await expectLater(
      svc.regenerateFinalize('m1'),
      throwsA(
        isA<AppError>().having(
          (AppError e) => e.message,
          'message',
          contains('录音文件已丢失'),
        ),
      ),
    );
    expect(engine.submitCalls, 0);
  });

  test('在途守卫：链路活着时先 abandon 再重启，第二条链路真实推进', () async {
    final _Repo repo = _Repo();
    final _Archive archive = _Archive();
    final _Engine engine = _Engine();
    final (TranscriptionService svc, _) = await bootWithWav(repo, archive, engine);
    repo.saved['m1'] = _meeting('m1');

    // 1) 启动第一条链路并挂住轮询（模拟「处理中」但实际在途）。
    final Completer<FiletransResult> gate = Completer<FiletransResult>();
    engine.waitGate = gate.future;
    await svc.startFinalize('m1', wavPath: archive.existingPath!);
    await _settle();
    expect(engine.submitCalls, 1, reason: '第一条链路已提交');

    // 2) 重新生成：必须先放弃旧链路（否则 start 幂等守卫会吞掉请求），
    //    再重新提交；随后放开 gate，第二条链路推进到 done。
    await svc.regenerateFinalize('m1');
    gate.complete(const FiletransResult(
      status: 'SUCCEEDED',
      segments: <TranscriptSegment>[],
    ));
    await _settle();

    expect(engine.submitCalls, 2, reason: '重新生成绕过幂等守卫真实重新提交');
    final Meeting m = repo.saved['m1']!;
    expect(m.finalizeStatus, FinalizeStatus.done, reason: '第二条链路推进到终态');
  });

  test('无纪要会议重新生成：终稿完成后自动触发纪要生成（无需二次点击）', () async {
    final _Repo repo = _Repo();
    final _Archive archive = _Archive();
    final _Engine engine = _Engine();
    final List<String> autoMinutes = <String>[];
    final (TranscriptionService svc, _) = await bootWithWav(
      repo,
      archive,
      engine,
      onAutoMinutes: autoMinutes.add,
    );
    repo.saved['m1'] = _meeting('m1', minutesMd: null);

    final Completer<FiletransResult> gate = Completer<FiletransResult>();
    engine.waitGate = gate.future;
    await svc.regenerateFinalize('m1');
    await _settle();

    gate.complete(
      FiletransResult(status: 'SUCCEEDED', segments: <TranscriptSegment>[_seg('s1')]),
    );
    await _settle();

    expect(engine.submitCalls, 1);
    expect(repo.saved['m1']!.finalizeStatus, FinalizeStatus.done);
    expect(autoMinutes, <String>['m1'], reason: '终稿 done 后应自动补生成纪要，不依赖二次点击');
  });

  test('旧链路迟到成功不覆盖新链路状态，也不吞掉新链路自动纪要', () async {
    final _Repo repo = _Repo();
    final _Archive archive = _Archive();
    final _Engine engine = _Engine();
    final List<String> autoMinutes = <String>[];
    final (TranscriptionService svc, _) = await bootWithWav(
      repo,
      archive,
      engine,
      onAutoMinutes: autoMinutes.add,
    );
    repo.saved['m1'] = _meeting('m1', minutesMd: null);

    // 1) 旧链路：提交成功并挂在轮询上。
    final Completer<FiletransResult> oldGate = Completer<FiletransResult>();
    engine.waitGate = oldGate.future;
    await svc.startFinalize('m1', wavPath: archive.existingPath!);
    await _settle();
    expect(engine.submitCalls, 1);

    // 2) 重新生成：旧链路作废，新链路提交并挂在新的轮询上。
    final Completer<FiletransResult> newGate = Completer<FiletransResult>();
    engine.waitGate = newGate.future;
    await svc.regenerateFinalize('m1');
    await _settle();
    expect(engine.submitCalls, 2);
    expect(repo.saved['m1']!.finalizeStatus, FinalizeStatus.pending);

    // 3) 旧链路晚到成功：静默丢弃（不落盘、不广播、不触发自动纪要）。
    oldGate.complete(
      FiletransResult(status: 'SUCCEEDED', segments: <TranscriptSegment>[_seg('old')]),
    );
    await _settle();
    expect(autoMinutes, isEmpty, reason: '失效旧链路不得触发自动纪要');
    final Meeting afterOld = repo.saved['m1']!;
    expect(afterOld.finalizeStatus, FinalizeStatus.pending,
        reason: '旧链路不得把状态改为 done');
    expect(afterOld.segments, isEmpty, reason: '旧链路不得覆盖逐字稿');

    // 4) 新链路成功：正常落盘并自动触发一次纪要生成。
    newGate.complete(
      FiletransResult(status: 'SUCCEEDED', segments: <TranscriptSegment>[_seg('new')]),
    );
    await _settle();
    expect(repo.saved['m1']!.finalizeStatus, FinalizeStatus.done);
    expect(autoMinutes, <String>['m1'], reason: '新链路完成后自动纪要只触发一次');
  });
}
