/// 筛选弹层 widget 测试：半屏弹出、组合选择、重置与应用、自定义日期区间。
library;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/domain/history_filter.dart';
import 'package:smart_minutes_flutter/ui/theme/app_theme.dart';
import 'package:smart_minutes_flutter/ui/widgets/history_filter_sheet.dart';

Future<void> _openSheet(
  WidgetTester tester, {
  required HistoryFilter initial,
  required void Function(HistoryFilter?) onResult,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('zh', 'CN'),
      supportedLocales: const <Locale>[Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildAppTheme(),
      home: Scaffold(
        body: Builder(
          builder: (BuildContext context) => Center(
            child: ElevatedButton(
              onPressed: () async {
                final HistoryFilter? result =
                    await showHistoryFilterSheet(context, initial: initial);
                onResult(result);
              },
              child: const Text('open-sheet'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open-sheet'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('组合选择时间/类型/状态/时长并应用，重置恢复不限', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    HistoryFilter? result;
    await _openSheet(
      tester,
      initial: const HistoryFilter(
        timeRange: HistoryTimeRange.today,
        kind: HistoryMeetingKind.recorded,
      ),
      onResult: (HistoryFilter? value) => result = value,
    );
    expect(tester.takeException(), isNull);

    final Finder sheet = find.byType(BottomSheet);
    expect(sheet, findsOneWidget);
    // 半屏高度（约 62% 视口）。
    expect(tester.getSize(sheet).height, closeTo(844 * 0.62, 30));
    expect(find.descendant(of: sheet, matching: find.text('筛选')), findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.textContaining('已选 2 项')),
      findsOneWidget,
    );

    // 重置：清空所有已选条件，应用按钮回到默认文案，重置按钮禁用。
    await tester.tap(find.byKey(const ValueKey<String>('history-filter-reset')));
    await tester.pump();
    expect(
      tester
          .widget<TextButton>(find.byKey(const ValueKey<String>('history-filter-reset')))
          .onPressed,
      isNull,
      reason: '已是默认条件时重置按钮禁用',
    );
    expect(
      find.descendant(of: sheet, matching: find.text('应用筛选')),
      findsOneWidget,
    );

    // 自由组合：今天 / 导入 / 已总结 / 60 分钟以上。
    await tester.tap(find.descendant(of: sheet, matching: find.text('今天')));
    await tester.pump();
    await tester.tap(find.descendant(of: sheet, matching: find.text('导入')));
    await tester.pump();
    await tester.tap(find.descendant(of: sheet, matching: find.text('已总结')));
    await tester.pump();
    final Finder over60 = find.descendant(of: sheet, matching: find.text('60 分钟以上'));
    await tester.ensureVisible(over60);
    await tester.tap(over60);
    await tester.pump();
    expect(
      find.descendant(of: sheet, matching: find.text('应用筛选（已选 4 项）')),
      findsOneWidget,
    );

    final Finder apply = find.descendant(
      of: sheet,
      matching: find.text('应用筛选（已选 4 项）'),
    );
    await tester.ensureVisible(apply);
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(result, isNotNull);
    expect(result!.timeRange, HistoryTimeRange.today);
    expect(result!.kind, HistoryMeetingKind.imported);
    expect(result!.minutesStatus, HistoryMinutesStatus.summarized);
    expect(result!.duration, HistoryDurationRange.over60);
    expect(result!.activeCount, 4);
  });

  testWidgets('自定义时间范围：打开日期区间选择器，确认后展示区间并应用', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    HistoryFilter? result;
    await _openSheet(
      tester,
      initial: const HistoryFilter(),
      onResult: (HistoryFilter? value) => result = value,
    );
    expect(tester.takeException(), isNull);

    final Finder sheet = find.byType(BottomSheet);
    final Finder customPill = find.descendant(of: sheet, matching: find.text('自定义'));
    await tester.ensureVisible(customPill);
    await tester.tap(customPill);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(DateRangePickerDialog), findsOneWidget,
        reason: '点自定义应打开日期区间选择器');

    // 直接用默认初始区间（近 7 天）点确定。
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.byType(DateRangePickerDialog), findsNothing);

    final Finder customRange =
        find.byKey(const ValueKey<String>('history-filter-custom-range'));
    expect(customRange, findsOneWidget, reason: '选完日期后展示自定义区间行');
    expect(
      find.descendant(
        of: customRange,
        matching: find.textContaining(' 至 '),
      ),
      findsOneWidget,
    );

    final Finder apply = find.descendant(of: sheet, matching: find.textContaining('应用筛选'));
    await tester.ensureVisible(apply);
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(result, isNotNull);
    expect(result!.timeRange, HistoryTimeRange.custom);
    expect(result!.customStart, isNotNull);
    expect(result!.customEnd, isNotNull);
    expect(result!.activeCount, 1);
    final DateTime now = DateTime.now();
    final DateTime today = DateTime(now.year, now.month, now.day);
    expect(result!.customEnd, today, reason: '默认区间结束日期为今天');
    expect(
      result!.customStart,
      DateTime(today.year, today.month, today.day - 6),
      reason: '默认区间开始日期为 6 天前',
    );
  });

  testWidgets('取消关闭弹层不回调', (WidgetTester tester) async {
    HistoryFilter? result;
    bool called = false;
    await _openSheet(
      tester,
      initial: const HistoryFilter(timeRange: HistoryTimeRange.today),
      onResult: (HistoryFilter? value) {
        called = true;
        result = value;
      },
    );
    expect(tester.takeException(), isNull);

    // 点击弹层外的遮罩关闭。
    await tester.tapAt(const Offset(195, 40));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(BottomSheet), findsNothing);
    expect(called, isTrue);
    expect(result, isNull, reason: '关闭弹层不应回传新条件');
  });
}
