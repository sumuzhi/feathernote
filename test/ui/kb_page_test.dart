/// 知识库问答页：索引状态展示、示例问题、RAG 流式回答与来源卡片。
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/backend/engine/mock/mock_engine.dart';
import 'package:smart_minutes_flutter/backend/kb/kb_service.dart';
import 'package:smart_minutes_flutter/backend/kb/kb_store.dart';
import 'package:smart_minutes_flutter/backend/storage/app_database.dart';
import 'package:smart_minutes_flutter/backend/storage/meeting_repository.dart';
import 'package:smart_minutes_flutter/core/config/app_config.dart';
import 'package:smart_minutes_flutter/domain/enums.dart';
import 'package:smart_minutes_flutter/domain/meeting.dart';
import 'package:smart_minutes_flutter/domain/segment.dart';
import 'package:smart_minutes_flutter/domain/speaker.dart';
import 'package:smart_minutes_flutter/ui/pages/kb_page.dart';
import 'package:smart_minutes_flutter/ui/providers/app_providers.dart';
import 'package:smart_minutes_flutter/ui/theme/app_theme.dart';

Future<void> _settle(WidgetTester tester, {int rounds = 30, int stepMs = 20}) async {
  for (int i = 0; i < rounds; i++) {
    await tester.pump(Duration(milliseconds: stepMs));
  }
}

Meeting _meeting({required String id, required String title, String? minutes}) {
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
    segments: const <TranscriptSegment>[],
    speakers: const <Speaker>[],
  );
}

Future<KbService> _pumpKb(
  WidgetTester tester, {
  required String llmReply,
  List<Meeting> meetings = const <Meeting>[],
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final AppDatabase db = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final DriftMeetingRepository repo = DriftMeetingRepository(db);
  for (final Meeting meeting in meetings) {
    await repo.saveMeeting(meeting);
  }
  final KbService kb = KbService(
    store: KbStore(db),
    persistence: repo,
    engine: MockEngine(llmReply: llmReply),
    cfg: AppConfig.defaults(),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        kbProvider.overrideWith((Ref ref) async => kb),
      ],
      child: MaterialApp(theme: buildAppTheme(), home: const KbPage()),
    ),
  );
  await _settle(tester);
  return kb;
}

void main() {
  testWidgets('有会议时展示索引状态与示例问题，提问后流式回答并列出来源', (WidgetTester tester) async {
    const String reply = '根据资料，Q4 市场预算追加 20% [1]。';
    await _pumpKb(
      tester,
      llmReply: reply,
      meetings: <Meeting>[
        _meeting(
          id: 'm1',
          title: 'Q4 预算评审',
          minutes: '# 核心结论\n\n本次会议确认 Q4 市场预算追加 20%。',
        ),
      ],
    );
    expect(tester.takeException(), isNull);
    expect(find.text('知识库'), findsOneWidget);
    expect(find.textContaining('已索引 1/1 场'), findsOneWidget);
    expect(find.textContaining('本地哈希'), findsOneWidget);
    expect(find.text('试着这样问'), findsOneWidget);
    expect(find.text('最近会议有哪些待办事项？'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '市场预算追加了多少？');
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _settle(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('市场预算追加了多少？'), findsOneWidget);
    expect(find.text(reply), findsOneWidget);
    expect(find.textContaining('《Q4 预算评审》纪要'), findsOneWidget);
    expect(find.text('[1]'), findsOneWidget);
  });

  testWidgets('点击示例问题直接发起问答', (WidgetTester tester) async {
    await _pumpKb(
      tester,
      llmReply: '暂无待办 [1]。',
      meetings: <Meeting>[
        _meeting(id: 'm1', title: '周会', minutes: '# 结论\n\n张三负责接口联调。'),
      ],
    );
    await tester.tap(find.text('最近会议有哪些待办事项？'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('最近会议有哪些待办事项？'), findsOneWidget);
    expect(find.text('暂无待办 [1]。'), findsOneWidget);
  });

  testWidgets('没有会议时展示空态', (WidgetTester tester) async {
    await _pumpKb(tester, llmReply: '不会用到');
    expect(tester.takeException(), isNull);
    expect(find.text('还没有可检索的会议'), findsOneWidget);
    expect(find.textContaining('已索引 0/0 场'), findsOneWidget);
    expect(find.text('试着这样问'), findsNothing);
  });
}
