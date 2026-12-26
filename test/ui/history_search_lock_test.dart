/// 回归：历史页收起态搜索保持紧凑头部与焦点；删空关键词立即恢复展开模式。
///
/// 场景：列表下滚到紧凑头部 → 点击紧凑搜索框输入 → 列表回到顶部 /
/// 结果为空切换空态时，头部保持紧凑、输入框不重建不失焦；
/// 删除全部关键词（退格删空 / 点清除按钮）后立即恢复展开正常模式，
/// 且焦点交回展开态搜索框，键盘不闪退。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/domain/enums.dart';
import 'package:smart_minutes_flutter/domain/meeting.dart';
import 'package:smart_minutes_flutter/ui/pages/history_page.dart';
import 'package:smart_minutes_flutter/ui/providers/app_providers.dart';
import 'package:smart_minutes_flutter/ui/theme/app_theme.dart';
import 'package:smart_minutes_flutter/ui/widgets/search_field.dart';

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

MeetingSummary _meeting(int i, DateTime now) => MeetingSummary(
      id: 'm$i',
      title: '会议记录 $i',
      createdAt: now.subtract(Duration(minutes: i * 5)),
      durationMs: 32 * 60 * 1000,
      speakerCount: 3,
      status: MeetingStatus.minutesReady,
      finalizeStatus: FinalizeStatus.done,
      hasMinutes: true,
      minutesPartial: false,
      minutesExcerpt: '这是第 $i 条会议纪要摘要，用于测试滚动收起与搜索',
    );

double _searchHeight(WidgetTester tester) =>
    tester.getSize(find.byType(SearchField)).height;

bool _searchFocused(WidgetTester tester) {
  final EditableText editable =
      tester.widget<EditableText>(find.byType(EditableText));
  return editable.focusNode.hasFocus;
}

void main() {
  testWidgets('历史页：收起态搜索保持紧凑，删空关键词立即恢复展开模式', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final DateTime now = DateTime.now();
    final List<MeetingSummary> meetings = <MeetingSummary>[
      for (int i = 0; i < 16; i++) _meeting(i, now),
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

    final Finder scrollView = find.byType(CustomScrollView);
    final Finder search = find.byType(SearchField);
    final Finder menu =
        find.byKey(const ValueKey<String>('history-filter-menu-button'));
    expect(search, findsOneWidget);
    expect(menu, findsOneWidget);
    expect(_searchHeight(tester), closeTo(48, 0.5), reason: '初始为展开态搜索框');

    // 下滚进入紧凑头部。
    await tester.drag(scrollView, const Offset(0, -180));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(menu, findsOneWidget, reason: '收起态右侧筛选菜单常驻');
    expect(_searchHeight(tester), closeTo(40, 0.5), reason: '收紧后输入框缩小');

    // 点击紧凑搜索框后输入。
    await tester.tap(search);
    await _settle(tester);
    expect(_searchFocused(tester), isTrue, reason: '紧凑搜索框应获得焦点');
    await tester.enterText(find.byType(TextField), '不存在的会议');
    await _settle(tester);
    expect(tester.takeException(), isNull);

    // 收起态搜索锁定：即使跳回顶部 / 切到搜索无结果，也不展示展开头部。
    expect(_searchFocused(tester), isTrue, reason: '输入框应保持焦点，键盘不收起');
    expect(_searchHeight(tester), closeTo(40, 0.5), reason: '输入框保持缩小形态');
    expect(
      tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels,
      0,
      reason: '搜索结果回到顶部',
    );
    expect(find.textContaining('没有找到'), findsOneWidget, reason: '空态在头部下方展示');

    // 删空关键词：立即退出收起锁定，恢复展开正常模式（48 高搜索框）。
    await tester.enterText(find.byType(TextField), '');
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(_searchHeight(tester), closeTo(48, 0.5),
        reason: '删除搜索关键词后应复原到正常展开模式');
    expect(find.textContaining('没有找到'), findsNothing, reason: '恢复列表展示');
    expect(_searchFocused(tester), isTrue,
        reason: '清空后焦点交回展开态搜索框，键盘不收起');
    expect(menu, findsOneWidget);

    // 再次下滚收起 → 输入 → 用清除按钮一次清空：同样恢复展开正常模式。
    await tester.drag(scrollView, const Offset(0, -180));
    await _settle(tester);
    expect(_searchHeight(tester), closeTo(40, 0.5));
    await tester.tap(search);
    await _settle(tester);
    await tester.enterText(find.byType(TextField), '会议');
    await _settle(tester);
    expect(_searchHeight(tester), closeTo(40, 0.5), reason: '收起态输入保持紧凑');
    final Finder clearButton = find.descendant(
      of: search,
      matching: find.byIcon(Icons.close),
    );
    expect(clearButton, findsOneWidget, reason: '收起态有输入时展示清除按钮');
    await tester.tap(clearButton);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(_searchHeight(tester), closeTo(48, 0.5),
        reason: '点清除按钮后应复原到正常展开模式');
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      isEmpty,
    );
    expect(_searchFocused(tester), isTrue, reason: '清除后保持键盘焦点');
  });
}
