/// 滚动动效回归：
/// 1. 历史页下滚：标题块缩小淡出，搜索框 + 时间过滤选择器置顶固定；上滚还原。
/// 2. 纪要页下滚：信息卡元信息隐藏，标题缩小，转写入口收敛为纯图标；上滚还原。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/ui/screens/history_screen.dart';
import 'package:smart_minutes_flutter/ui/screens/minutes_screen.dart';
import 'package:smart_minutes_flutter/ui/theme/app_theme.dart';
import 'package:smart_minutes_flutter/ui/widgets/filter_chips.dart';
import 'package:smart_minutes_flutter/ui/widgets/history_card.dart';
import 'package:smart_minutes_flutter/ui/widgets/minutes_card.dart';
import 'package:smart_minutes_flutter/ui/widgets/search_field.dart';

void _setViewport(WidgetTester tester, Size logical) {
  tester.view.physicalSize = logical;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

HistoryItemView _item(int i) => HistoryItemView(
  title: '会议记录 $i',
  description: '这是第 $i 条会议纪要摘要，用于测试滚动收起动效',
  meta: '32 分钟 · 今天 09:12 · 3 人',
);

MinutesView _minutes() => MinutesView(
  title: '✦ AI 纪要',
  modelTag: 'qwen3.7-plus',
  abstractText: '本次会议围绕产品规划展开讨论，明确了下一阶段的重点方向。',
  sections: <MinutesSectionView>[
    for (int i = 0; i < 12; i++)
      MinutesSectionView(
        title: '分节 $i',
        items: <String>['要点 A$i：确认交付节奏与负责人。', '要点 B$i：同步风险与后续跟进。'],
      ),
  ],
  transcriptChars: '1,860 字 ›',
  onOpenTranscript: () {},
);

void main() {
  testWidgets('历史页：下滚标题缩小淡出并固定搜索/筛选，上滚还原', (WidgetTester tester) async {
    _setViewport(tester, const Size(390, 844));
    final List<HistoryItemView> items = <HistoryItemView>[
      for (int i = 0; i < 16; i++) _item(i),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: HistoryScreen(
          variant: HistoryVariant.longList,
          filters: const <FilterChipView>[
            FilterChipView(label: '全部', selected: true),
            FilterChipView(label: '今天'),
            FilterChipView(label: '本周'),
            FilterChipView(label: '已总结'),
          ],
          selectedFilter: 0,
          onFilterChanged: (int _) {},
          onFilterButton: () {},
          onTabTap: (int _) {},
          onStartRecording: () {},
          items: items,
          groups: <HistoryGroupView>[HistoryGroupView(day: '今天', items: items)],
        ),
      ),
    );
    await _settle(tester);
    expect(tester.takeException(), isNull);

    final Finder scrollView = find.byType(CustomScrollView);
    final Finder search = find.byType(SearchField);
    final Finder chips = find.byType(FilterChipRow);
    final double searchTopBefore = tester.getTopLeft(search).dy;
    final double chipsTopBefore = tester.getTopLeft(chips).dy;
    expect(searchTopBefore, greaterThan(30), reason: '初始状态标题块占据顶部空间');

    await tester.drag(scrollView, const Offset(0, -180));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    final double searchTopAfter = tester.getTopLeft(search).dy;
    final double chipsTopAfter = tester.getTopLeft(chips).dy;
    expect(searchTopAfter, lessThan(2), reason: '搜索框应吸附在顶部');
    expect(chipsTopAfter, lessThanOrEqualTo(searchTopAfter + 65),
        reason: '时间筛选器应紧随搜索框固定');
    expect(chipsTopAfter, lessThan(chipsTopBefore), reason: '筛选块随滚动上移并固定');

    // 标题块透明度已随滚动淡出（Opacity 祖先中出现低透明度）。
    final Iterable<Opacity> titleOpacities = tester.widgetList<Opacity>(
      find.ancestor(of: find.text('历史记录'), matching: find.byType(Opacity)),
    );
    expect(
      titleOpacities.any((Opacity o) => o.opacity < 0.2),
      isTrue,
      reason: '标题块应随滚动缩小淡出',
    );

    // 上滚回顶部：还原初始布局。
    await tester.drag(scrollView, const Offset(0, 300));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(tester.getTopLeft(search).dy, closeTo(searchTopBefore, 1.0));
    expect(tester.getTopLeft(chips).dy, closeTo(chipsTopBefore, 1.0));
  });

  testWidgets('纪要页：下滚隐藏 metadata、转写入口收敛为图标，上滚还原', (WidgetTester tester) async {
    _setViewport(tester, const Size(390, 844));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: MinutesScreen(
          generatedAt: '生成于 09:12',
          meetingTitle: 'Q3 产品规划评审',
          meetingMeta: '32 分钟 · 3 位说话人 · 今天 09:12',
          badgeText: '已完成',
          minutes: _minutes(),
          onClose: () {},
          onShare: () {},
          onExport: () {},
          onFavorite: () {},
        ),
      ),
    );
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('查看完整转写'), findsOneWidget);
    expect(find.text('1,860 字 ›'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('meeting-info-compact-row')), findsNothing,
        reason: '未滚动时为完整信息卡');

    final Finder scrollView = find.byType(CustomScrollView);
    await tester.drag(scrollView, const Offset(0, -180));
    await _settle(tester);
    expect(tester.takeException(), isNull);

    // 滚动后进入紧凑形态：标题缩小、metadata 淡出、转写入口只剩图标（无文案/字数）。
    final Finder compactRow = find.byKey(const ValueKey<String>('meeting-info-compact-row'));
    expect(compactRow, findsOneWidget, reason: '滚动后信息卡应进入紧凑收起态');
    final Text compactTitle = tester.widget<Text>(
      find.byKey(const ValueKey<String>('meeting-info-compact-title')),
    );
    expect(compactTitle.style?.fontSize, lessThan(22), reason: '会议标题应缩小');
    expect(
      find.byKey(const ValueKey<String>('meeting-info-compact-transcript')),
      findsOneWidget,
      reason: '查看完整转写应收敛为纯图标',
    );
    // 紧凑行内不再展示「查看完整转写」与字数。
    expect(
      find.descendant(of: compactRow, matching: find.text('查看完整转写')),
      findsNothing,
    );
    expect(
      find.descendant(of: compactRow, matching: find.text('1,860 字 ›')),
      findsNothing,
    );

    // 上滚回顶部：恢复完整信息卡。
    await tester.drag(scrollView, const Offset(0, 300));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey<String>('meeting-info-compact-row')), findsNothing);
    expect(find.text('32 分钟 · 3 位说话人 · 今天 09:12'), findsOneWidget);
  });
}
