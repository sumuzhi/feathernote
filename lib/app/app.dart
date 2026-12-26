/// 应用根组件：主题 + 路由 + 全局 Toast 浮层。
library;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/log/log.dart';
import '../core/update/app_update.dart';
import '../ui/providers/app_providers.dart';
import '../ui/router/app_router.dart';
// routeObserver 从 app_router.dart 导出，无需额外导入。
import '../ui/theme/app_theme.dart';
import '../ui/widgets/app_toast.dart';
import '../ui/widgets/update_dialog.dart';

/// 全局滚动行为：**关闭过度滑动（overscroll）与滚动条（scrollbars）**。
///
/// 不设置时落到 `MaterialScrollBehavior` 默认值，在 Android 上表现为：
/// - 12+ 的**拉伸回弹**（用户反馈的「果冻感」）；
/// - 滚动时**右缘灰色滚动条**（用户反馈「页面右侧出现 bug」——录音实时列表
///   自动滚动与「我的」页滚动时都会触发）。这里：
/// - `overscroll: false` + `ClampingScrollPhysics` 硬停不回弹；
/// - `scrollbars: false` 不渲染滚动条（对齐 iOS 风格设计稿）。
///
/// 通过 `MaterialApp.scrollBehavior` 全局生效，覆盖历史列表、转写列表、
/// 纪要页、设置页以及横向 chips 等所有可滚动区域。
ScrollBehavior buildAppScrollBehavior() {
  return const MaterialScrollBehavior().copyWith(
    overscroll: false,
    scrollbars: false,
    physics: const ClampingScrollPhysics(),
  );
}

/// 智能会议纪要 App。
class SmartMinutesApp extends StatelessWidget {
  /// 构造根组件。
  const SmartMinutesApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: '声羽 FeatherNote',
      debugShowCheckedModeBanner: false,
      // 中文系统控件文案（日期范围选择器等 Material 内置控件）。
      locale: const Locale('zh', 'CN'),
      supportedLocales: const <Locale>[
        Locale('zh', 'CN'),
        Locale('en'),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildAppTheme(),
      scrollBehavior: buildAppScrollBehavior(),
      routerConfig: appRouter,
      builder: (BuildContext context, Widget? child) =>
          AnnotatedRegion<SystemUiOverlayStyle>(
            value: const SystemUiOverlayStyle(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness: Brightness.dark,
              statusBarBrightness: Brightness.light,
            ),
            child: _UpdatePrompt(
              child: _ToastLayer(child: child ?? const SizedBox.shrink()),
            ),
          ),
    );
  }
}

/// 启动期版本更新检查封装。
///
/// 包裹在 Toast 层之外、MaterialApp.builder 之内——注意该位置在 Navigator
/// **之外**，弹窗必须借路由根 Navigator 的 context（见 [_UpdatePromptState._check]）。
/// 仅在每次启动（widget 首次挂载）检查一次：拉取远端 manifest 与本地 versionCode
/// 比较，发现更高版本则弹窗；任何失败静默忽略，不阻断启动。debug 构建跳过。
class _UpdatePrompt extends ConsumerStatefulWidget {
  /// 构造检查封装。
  const _UpdatePrompt({required this.child});

  final Widget child;

  @override
  ConsumerState<_UpdatePrompt> createState() => _UpdatePromptState();
}

class _UpdatePromptState extends ConsumerState<_UpdatePrompt> {
  bool _checked = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    if (_checked) return;
    _checked = true;
    // ⚠️ debug 构建跳过：debug 的 versionCode 是裸 buildNumber（无
    // split-per-abi 的 2000× ABI 偏移），与线上远端比较必然「有更新」→
    // 每次调试启动都误弹更新框（真机实测连带暴露下方 Navigator 崩溃）。
    // 更新提示只在 release 构建启用。
    if (kDebugMode) {
      logDebug('update', 'debug 构建跳过启动期更新检查');
      return;
    }
    final String url = ref.read(appConfigProvider).updateManifestUrl;
    final AppUpdateChecker checker = AppUpdateChecker(manifestUrl: url);
    logDebug('update', '启动期更新检查开始', <String, Object?>{'manifest': url});
    UpdateDecision decision;
    try {
      // 冷启动兜底：网络可能尚未就绪，首次失败等 5 秒重试一次，仍失败静默放弃。
      decision = await checker.checkStrict();
    } catch (firstError) {
      logWarn('update', '启动期首次检查失败，5 秒后重试一次：$firstError');
      await Future<void>.delayed(const Duration(seconds: 5));
      try {
        decision = await checker.checkStrict();
      } catch (retryError) {
        logWarn('update', '启动期重试仍失败（静默放弃，不阻断启动）：$retryError');
        return;
      }
    }
    if (!mounted) return;
    if (decision.available && decision.remote != null) {
      // ⚠️ 本 State 位于 MaterialApp.builder 内、Navigator **之外**——用它自己
      // 的 context 弹窗会抛「Navigator operation requested with a context that
      // does not include a Navigator」（真机实测崩溃）。改用路由的根 Navigator
      // context；尚未挂载（极早启动失败）则本次跳过，下次启动自然重试。
      final BuildContext? navContext =
          appRouter.routerDelegate.navigatorKey.currentContext;
      if (navContext == null) {
        logWarn('update', '根 Navigator 尚未挂载，跳过本次更新提示');
        return;
      }
      await showAppUpdateDialog(navContext, decision.remote!);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 把全局 Toast 包在 MaterialApp 之上（以获得 Directionality / Overlay 环境）。
class _ToastLayer extends ConsumerWidget {
  const _ToastLayer({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ToastMessage? message = ref.watch(toastProvider);
    return AppToastOverlay(
      message: message,
      // × 手动关闭（用户要求：toast 挡住顶部操作时可以立刻关掉）。
      onClose: () => ref.read(toastProvider.notifier).clear(),
      child: child,
    );
  }
}
