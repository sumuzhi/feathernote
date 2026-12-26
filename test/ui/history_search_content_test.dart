/// 回归：历史页搜索除标题与卡片预览外，还应匹配纪要正文内容。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/domain/enums.dart';
import 'package:smart_minutes_flutter/domain/meeting.dart';
import 'package:smart_minutes_flutter/ui/pages/history_page.dart';
import 'package:smart_minutes_flutter/ui/providers/app_providers.dart';
import 'package:smart_minutes_flutter/ui/theme/app_theme.dart';

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

MeetingSummary _meeting({
  required String id,
  required String title,
  required String excerpt,
  required String content,
}) =>
    MeetingSummary(
      id: id,
      title: title,
      createdAt: DateTime.now(),
      durationMs: 30 * 60 * 1000,
      speakerCount: 3,
      status: MeetingStatus.minutesReady,
      finalizeStatus: FinalizeStatus.done,
      hasMinutes: true,
      minutesPartial: false,
      minutesExcerpt: excerpt,
      minutesContent: content,
    );

void main() {
  testWidgets('历史页搜索可命中纪要正文（标题/预览不含关键词）', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final List<MeetingSummary> meetings = <MeetingSummary>[
      _meeting(
        id: 'a',
        title: '周会同步',
        excerpt: '本周进度同步',
        content: '# 核心观点\n\n## 预算评审\n\n本次会议确认 Q4 市场预算追加 20%，'
            '并同步 Q4 Roadmap 排期。',
      ),
      _meeting(
        id: 'b',
        title: '产品评审',
        excerpt: '设计稿走查',
        content: '# 核心观点\n\n交互细节确认，下周输出终稿。',
      ),
      _meeting(
        id: 'c',
        title: '客户回访',
        excerpt: '满意度回访',
        content: '# 核心观点\n\n客户续约意向明确。',
      ),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          meetingsProvider.overrideWith(
            (Ref ref) => Stream<List<MeetingSummary>>.value(meetings),
          ),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const HistoryPage(),
        ),
      ),
    );
    await _settle(tester);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('周会同步'), findsOneWidget);
    expect(find.text('产品评审'), findsOneWidget);
    expect(find.text('客户回访'), findsOneWidget);

    // 关键词只出现在纪要正文（标题与卡片预览均不含）。
    await tester.enterText(find.byType(TextField), '市场预算');
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('周会同步'), findsOneWidget, reason: '纪要正文命中应保留该记录');
    expect(find.text('产品评审'), findsNothing);
    expect(find.text('客户回访'), findsNothing);

    // 英文关键词大小写不敏感，同样命中纪要正文。
    await tester.enterText(find.byType(TextField), 'roadmap');
    await _settle(tester);
    expect(find.text('周会同步'), findsOneWidget, reason: '纪要正文英文应忽略大小写命中');
    expect(find.text('客户回访'), findsNothing);

    // 另一条记录的正文关键词。
    await tester.enterText(find.byType(TextField), '续约意向');
    await _settle(tester);
    expect(find.text('客户回访'), findsOneWidget);
    expect(find.text('周会同步'), findsNothing);

    // 正文也无命中 → 空态。
    await tester.enterText(find.byType(TextField), '完全不存在的关键词');
    await _settle(tester);
    expect(find.textContaining('没有找到'), findsOneWidget);
    expect(find.text('周会同步'), findsNothing);
  });
}
