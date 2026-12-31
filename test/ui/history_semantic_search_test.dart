/// 历史页语义召回叠加：子串未命中时，本地向量库可从逐字稿召回对应会议。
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
import 'package:smart_minutes_flutter/ui/pages/history_page.dart';
import 'package:smart_minutes_flutter/ui/providers/app_providers.dart';
import 'package:smart_minutes_flutter/ui/theme/app_theme.dart';

Future<void> _settle(WidgetTester tester, {int rounds = 8, int stepMs = 20}) async {
  for (int i = 0; i < rounds; i++) {
    await tester.pump(Duration(milliseconds: stepMs));
  }
}

MeetingSummary _summary({required String id, required String title, required String content}) {
  return MeetingSummary(
    id: id,
    title: title,
    createdAt: DateTime.now(),
    durationMs: 30 * 60 * 1000,
    speakerCount: 3,
    status: MeetingStatus.minutesReady,
    finalizeStatus: FinalizeStatus.done,
    hasMinutes: true,
    minutesPartial: false,
    minutesExcerpt: '概要',
    minutesContent: content,
  );
}

Meeting _meeting({
  required String id,
  required String title,
  required String minutes,
  List<TranscriptSegment> segments = const <TranscriptSegment>[],
}) {
  return Meeting(
    id: id,
    title: title,
    createdAt: DateTime.now(),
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

void main() {
  testWidgets('搜索词只出现在逐字稿时，语义召回把该会议补进历史列表', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final AppDatabase db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final DriftMeetingRepository repo = DriftMeetingRepository(db);
    await repo.saveMeeting(
      _meeting(
        id: 'a',
        title: '周会同步',
        minutes: '# 本周同步\n\n项目进度正常。',
        segments: <TranscriptSegment>[
          const TranscriptSegment(
            meetingId: 'a',
            segmentId: 'seg_1',
            ordinal: 0,
            speakerId: 'spk_1',
            speakerName: '张三',
            text: '报销流程需要财务审批后提交',
            startTime: 0,
            endTime: 4000,
            confidence: 0.9,
            seqStart: 0,
            seqEnd: 9,
          ),
        ],
      ),
    );
    await repo.saveMeeting(
      _meeting(
        id: 'b',
        title: '产品评审',
        minutes: '# 设计走查\n\n交互细节确认，下周输出终稿。',
      ),
    );

    final KbService kb = KbService(
      store: KbStore(db),
      persistence: repo,
      engine: MockEngine(),
      cfg: AppConfig.defaults(),
    );
    final List<MeetingSummary> summaries = <MeetingSummary>[
      _summary(id: 'a', title: '周会同步', content: '# 本周同步\n\n项目进度正常。'),
      _summary(id: 'b', title: '产品评审', content: '# 设计走查\n\n交互细节确认，下周输出终稿。'),
    ];

    final ProviderContainer container = ProviderContainer(
      overrides: [
        meetingsProvider.overrideWith(
          (Ref ref) => Stream<List<MeetingSummary>>.value(summaries),
        ),
        kbProvider.overrideWith((Ref ref) async => kb),
      ],
    );
    addTearDown(container.dispose);
    // 先读一次，让 kbProvider 元素存在（历史页只在服务已存在时启用语义召回）。
    await container.read(kbProvider.future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(theme: buildAppTheme(), home: const HistoryPage()),
      ),
    );
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('周会同步'), findsOneWidget);
    expect(find.text('产品评审'), findsOneWidget);

    // 「报销流程」不在标题 / 摘要预览 / 纪要正文里，只在逐字稿中。
    await tester.enterText(find.byType(TextField), '报销流程');
    // 等防抖（350ms）+ 增量索引 + 检索。
    await _settle(tester, rounds: 60, stepMs: 30);
    expect(tester.takeException(), isNull);
    expect(find.text('周会同步'), findsOneWidget, reason: '逐字稿语义命中应召回该会议');
    expect(find.text('产品评审'), findsNothing);
  });
}
