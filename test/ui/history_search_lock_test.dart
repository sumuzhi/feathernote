/// 回归：历史页收起态搜索不应闪烁回展开头部。
///
/// 场景：列表下滚到紧凑头部 → 点击紧凑搜索框输入 → 列表回到顶部 /
/// 结果为空切换空态时，头部保持紧凑、输入框不重建不失焦；清除搜索并失焦后
/// 才恢复展开头部。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/ui/screens/history_screen.dart';
import 'package:smart_minutes_flutter/ui/theme/app_theme.dart';
import 'package:smart_minutes_flutter/ui/widgets/filter_chips.dart';
import 'package:smart_minutes_flutter/ui/widgets/history_card.dart';
import 'package:smart_minutes_flutter/ui/widgets/search_field.dart';

HistoryItemView _item(int i) => HistoryItemView(
  title: '会议记录 $i',
  description: '这是第 $i 条会议纪要摘要，用于测试滚动收起与搜索',
  meta: '32 分钟 · 今天 09:12 · 3 人',
);

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  testWidgets('历史页：收起态搜索保持紧凑头部与焦点，空结果不闪回展开态', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final ScrollController scroll = ScrollController();
    final TextEditingController text = TextEditingController();
    final FocusNode compactFocus = FocusNode();
    final List<HistoryItemView> items = <HistoryItemView>[
      for (int i = 0; i < 16; i++) _item(i),
    ];
    String query = '';
    bool locked = false;
    HistoryVariant variant = HistoryVariant.longList;
    late StateSetter setOuter;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            setOuter = setState;
            return HistoryScreen(
              variant: variant,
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
              searchController: text,
              scrollController: scroll,
              compactHeaderLocked: locked,
              compactSearchFocusNode: compactFocus,
              keyword: query,
              onSearchChanged: (String value) {
                setState(() {
                  query = value;
                  if (compactFocus.hasFocus) locked = true;
                  // 模拟真实页面：无命中时切到搜索无结果变体。
                  variant = value.isEmpty
                      ? HistoryVariant.longList
                      : HistoryVariant.searchEmpty;
                });
                if (scroll.hasClients) scroll.jumpTo(0);
              },
              onSearchClear: () {
                text.clear();
                setState(() {
                  query = '';
                  variant = HistoryVariant.longList;
                  if (!compactFocus.hasFocus) locked = false;
                });
                if (scroll.hasClients) scroll.jumpTo(0);
              },
              items: items,
              groups: <HistoryGroupView>[
                HistoryGroupView(day: '今天', items: items),
              ],
            );
          },
        ),
      ),
    );
    await _settle(tester);
    expect(tester.takeException(), isNull);

    // 下滚进入紧凑头部。
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -180));
    await _settle(tester);
    expect(
      find.byKey(const ValueKey<String>('history-filter-dropdown')),
      findsOneWidget,
    );

    // 点击紧凑搜索框后输入。
    await tester.tap(find.byType(SearchField));
    await _settle(tester);
    expect(compactFocus.hasFocus, isTrue, reason: '紧凑搜索框应获得焦点');
    await tester.enterText(find.byType(TextField), '不存在的会议');
    await _settle(tester);
    expect(tester.takeException(), isNull);

    // 收起态搜索锁定：即使跳回顶部 / 切到搜索无结果，也不展示展开头部。
    expect(locked, isTrue);
    expect(compactFocus.hasFocus, isTrue, reason: '输入框应保持焦点，键盘不收起');
    expect(find.byType(FilterChipRow), findsNothing, reason: '不应闪回展开态 chips');
    expect(
      find.byKey(const ValueKey<String>('history-filter-dropdown')),
      findsOneWidget,
      reason: '紧凑头部应保持',
    );
    expect(
      tester.getSize(find.byType(SearchField)).height,
      closeTo(40, 0.5),
      reason: '输入框保持缩小形态',
    );
    expect(scroll.offset, 0, reason: '搜索结果回到顶部');
    expect(find.textContaining('没有找到'), findsOneWidget, reason: '空态在头部下方展示');

    // 失焦且清空关键词后恢复正常展开头部。
    compactFocus.unfocus();
    await tester.pump();
    setOuter(() => locked = false);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(FilterChipRow), findsOneWidget, reason: '退出搜索后恢复展开头部');
  });
}
