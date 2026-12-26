/// Toast 紧凑样式契约（用户要求：小字号、单行、报错无前置图标）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/ui/widgets/app_toast.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('warning toast 不显示前置图标，文字单行', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        const AppToast(
          message: ToastMessage(text: '检查更新失败，请重试', tone: ToastTone.warning),
        ),
      ),
    );
    expect(find.byType(Icon), findsNothing);
    final Text text = tester.widget<Text>(find.text('检查更新失败，请重试'));
    expect(text.maxLines, 1);
    expect(text.style?.fontSize, lessThanOrEqualTo(13));
  });

  testWidgets('info toast 保留小图标且单行', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        const AppToast(
          message: ToastMessage(text: '已复制', tone: ToastTone.info),
        ),
      ),
    );
    expect(find.byIcon(Icons.info_outline_rounded), findsOneWidget);
    expect(tester.widget<Text>(find.text('已复制')).maxLines, 1);
  });

  testWidgets('断线 toast 合并为一行且不显示图标', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        AppActionToast(
          title: '网络连接中断',
          subtitle: '正在本地缓存音频，恢复后自动续传',
          actionLabel: '重试',
          onAction: () {},
        ),
      ),
    );
    expect(find.byType(Icon), findsNothing);
    final Finder combined = find.textContaining('网络连接中断');
    expect(combined, findsOneWidget);
    expect(tester.widget<Text>(combined).maxLines, 1);
  });
}
