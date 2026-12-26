/// 滚动动效回归：
/// 1. 历史页下滚：标题块缩小淡出，搜索框缩小（去掉阴影）+ 筛选菜单按钮固定在右侧；
///    点击菜单按钮弹出半屏筛选弹层组合筛选；上滚还原。
/// 2. 纪要页下滚：信息卡元信息隐藏，标题缩小，转写入口收敛为纯图标；上滚还原。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/domain/history_filter.dart';
import 'package:smart_minutes_flutter/ui/screens/history_screen.dart';
import 'package:smart_minutes_flutter/ui/screens/minutes_screen.dart';
import 'package:smart_minutes_flutter/ui/theme/app_theme.dart';
import 'package:smart_minutes_flutter/ui/widgets/filter_chips.dart';
import 'package:smart_minutes_flutter/ui/widgets/history_card.dart';
import 'package:smart_minutes_flutter/ui/widgets/meeting_info_card.dart';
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

/// 取出搜索框外层卡片 Container 的阴影（收起态应为 null）。
BoxShadow? _searchShadow(WidgetTester tester) {
  final Iterable<Container> containers = tester.widgetList<Container>(
    find.descendant(of: find.byType(SearchField), matching: find.byType(Container)),
  );
  final BoxDecoration decoration = containers
      .map((Container c) => c.decoration)
      .whereType<BoxDecoration>()
      .firstWhere((BoxDecoration d) => d.color == AppColors.card);
  final List<BoxShadow>? shadows = decoration.boxShadow;
  return (shadows == null || shadows.isEmpty) ? null : shadows.first;
}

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
  testWidgets('历史页：下滚输入框缩小去阴影、右侧菜单弹半屏筛选，上滚还原', (
    WidgetTester tester,
  ) async {
    _setViewport(tester, const Size(390, 844));
    final List<HistoryItemView> items = <HistoryItemView>[
      for (int i = 0; i < 16; i++) _item(i),
    ];
    HistoryFilter? pickedFilter;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: HistoryScreen(
          variant: HistoryVariant.longList,
          filter: const HistoryFilter(),
          onFilterChanged: (HistoryFilter next) => pickedFilter = next,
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
    final Finder menu = find.byKey(const ValueKey<String>('history-filter-menu-button'));
    final double searchTopBefore = tester.getTopLeft(search).dy;
    final double searchHeightBefore = tester.getSize(search).height;
    expect(searchTopBefore, greaterThan(30), reason: '初始状态标题块占据顶部空间');
    expect(searchHeightBefore, closeTo(48, 0.5));
    expect(menu, findsOneWidget, reason: '筛选菜单按钮常驻搜索框右侧');
    expect(find.byType(FilterChipRow), findsNothing, reason: '不再有展开的 chips 行');
    expect(_searchShadow(tester), isNotNull, reason: '展开态搜索框带卡片阴影');

    await tester.drag(scrollView, const Offset(0, -180));
    await _settle(tester);
    expect(tester.takeException(), isNull);

    // 收起后：输入框缩小且去掉阴影，筛选菜单按钮固定在右侧同行。
    expect(find.byType(FilterChipRow), findsNothing, reason: '收起后无 chips 行');
    expect(find.byType(SearchField), findsOneWidget);
    expect(menu, findsOneWidget, reason: '收起后保留筛选菜单按钮');
    final double searchTopAfter = tester.getTopLeft(search).dy;
    final double searchHeightAfter = tester.getSize(search).height;
    expect(searchTopAfter, lessThan(20), reason: '紧凑行吸附在顶部');
    expect(searchHeightAfter, lessThan(searchHeightBefore), reason: '输入框缩小');
    expect(searchHeightAfter, closeTo(40, 0.5));
    expect(_searchShadow(tester), isNull, reason: '缩小输入框区块去掉阴影');
    final Offset menuTopLeft = tester.getTopLeft(menu);
    final Offset searchTopLeft = tester.getTopLeft(search);
    expect(menuTopLeft.dx, greaterThan(searchTopLeft.dx),
        reason: '筛选菜单位于输入框右侧');
    expect(menuTopLeft.dy, closeTo(searchTopLeft.dy, 1.0),
        reason: '菜单与输入框同行对齐');

    // 点击菜单按钮弹出半屏筛选弹层，自由组合时间范围 / 类型 / 纪要状态 / 时长。
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(BottomSheet), findsOneWidget, reason: '弹出半屏筛选弹层');
    final Finder sheet = find.byType(BottomSheet);
    for (final String section in <String>['时间范围', '类型', '纪要状态', '时长']) {
      expect(
        find.descendant(of: sheet, matching: find.text(section)),
        findsOneWidget,
        reason: '筛选弹层应包含「$section」分区',
      );
    }
    final Finder todayPill = find.descendant(of: sheet, matching: find.text('今天'));
    await tester.ensureVisible(todayPill);
    await tester.tap(todayPill);
    await tester.pump();
    final Finder summarizedPill = find.descendant(of: sheet, matching: find.text('已总结'));
    await tester.ensureVisible(summarizedPill);
    await tester.tap(summarizedPill);
    await tester.pump();
    final Finder durationPill = find.descendant(of: sheet, matching: find.text('15 分钟内'));
    await tester.ensureVisible(durationPill);
    await tester.tap(durationPill);
    await tester.pump();
    final Finder applyButton = find.descendant(
      of: sheet,
      matching: find.textContaining('应用筛选'),
    );
    await tester.ensureVisible(applyButton);
    await tester.tap(applyButton);
    await tester.pumpAndSettle();
    expect(pickedFilter, isNotNull, reason: '点应用筛选应回传新条件');
    expect(pickedFilter!.timeRange, HistoryTimeRange.today);
    expect(pickedFilter!.minutesStatus, HistoryMinutesStatus.summarized);
    expect(pickedFilter!.duration, HistoryDurationRange.within15);
    expect(pickedFilter!.kind, HistoryMeetingKind.all);
    expect(pickedFilter!.activeCount, 3);
    expect(tester.takeException(), isNull);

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
    expect(tester.getSize(search).height, closeTo(searchHeightBefore, 0.5));
    expect(menu, findsOneWidget);
    expect(_searchShadow(tester), isNotNull, reason: '还原后搜索框恢复阴影');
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

    // header 与内容面板之间保留间隙，内容面板顶部为圆角。
    final Finder sheet = find.byKey(const ValueKey<String>('minutes-content-sheet'));
    expect(
      tester.getTopLeft(sheet).dy - tester.getBottomLeft(find.byType(MeetingInfoCard)).dy,
      closeTo(12, 1.0),
      reason: '信息卡与内容面板之间应有 gap',
    );
    final ClipRRect sheetClip =
        tester.widget<ClipRRect>(find.byKey(const ValueKey<String>('minutes-content-clip')));
    expect(
      sheetClip.borderRadius,
      const BorderRadius.vertical(top: Radius.circular(AppRadius.card)),
      reason: '内容面板顶部应有圆角',
    );

    final Finder scrollView = find.byType(CustomScrollView);
    await tester.drag(scrollView, const Offset(0, -180));
    await _settle(tester);
    expect(tester.takeException(), isNull);

    // 滚动收起后 gap 仍保留且内容面板未被 header 贴住。
    final double sheetGapAfter =
        tester.getTopLeft(sheet).dy - tester.getBottomLeft(find.byType(MeetingInfoCard)).dy;
    expect(sheetGapAfter, closeTo(12, 1.0),
        reason: '滚动后 header 与 content 仍需保留 gap');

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
