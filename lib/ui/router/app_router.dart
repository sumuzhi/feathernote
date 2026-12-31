/// 路由表。
///
/// - 三个 Tab 页（录音 `/`、历史 `/history`、我的 `/profile`）各自渲染底部
///   TabBar（对齐 HTML 每屏自带 `.tabbar` 的结构），因此**不使用 ShellRoute**；
/// - 纪要页 `/meeting/:id` 与完整转写页 `/meeting/:id/transcript` 是压栈页，
///   底部为 CTA 而非 TabBar（对齐屏 03 / 07 / 11 / 12）；
/// - `/gallery`（屏幕目录）**仅 debug 构建注册**，用于逐屏对照评审。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../domain/meeting.dart';
import '../providers/recorder_controller.dart';
import '../pages/history_page.dart';
import '../pages/home_page.dart';
import '../pages/data_export_page.dart';
import '../pages/summary_prompt_edit_page.dart';
import '../pages/summary_prompt_page.dart';
import '../../backend/services/summary_prompts.dart' show SummaryPrompt;
import '../pages/import_page.dart';
import '../pages/kb_page.dart';
import '../pages/meeting_page.dart';
import '../pages/profile_page.dart';
import '../pages/transcript_page.dart';
import '../providers/app_providers.dart';
import '../screens/gallery_screen.dart';
import '../screens/splash_screen.dart';
import '../widgets/app_toast.dart';

/// 全局路由。
///
/// **导航形态**：Tab 三页之间用 `go()` 平铺切换；详情页（纪要 / 转写 /
/// 屏幕目录）一律 `push()` 压栈 —— 系统返回键在压栈页由 Navigator 原生
/// pop，天然「返回上一步」（见 [AppBackHandler]）。
///
/// **统一页面过渡**：所有路由都走 [_transitionPage]（淡入 + 8px 上移，220ms）。
/// 此前用默认 `builder`，切页是"硬切"，特别是「完整转写 → 生成纪要 → 纪要页」
/// 这条链路会明显闪一下；全局加过渡后不再有裸切帧。
final GoRouter appRouter = GoRouter(
  initialLocation: '/splash',
  // 路由事件转发给 routeObserver（页面级副作用，如转写页退出停播）。
  observers: <NavigatorObserver>[routeObserver],
  routes: <RouteBase>[
    GoRoute(
      path: '/splash',
      name: 'splash',
      pageBuilder: (BuildContext context, GoRouterState state) =>
          _tabPage(state, const SplashScreen()),
    ),
    GoRoute(
      path: '/',
      name: 'record',
      pageBuilder: (BuildContext context, GoRouterState state) =>
          _tabPage(state, const HomePage()),
    ),
    GoRoute(
      path: '/history',
      name: 'history',
      pageBuilder: (BuildContext context, GoRouterState state) =>
          _tabPage(state, const HistoryPage()),
    ),
    GoRoute(
      path: '/profile',
      name: 'profile',
      pageBuilder: (BuildContext context, GoRouterState state) =>
          _tabPage(state, const ProfilePage()),
    ),
    GoRoute(
      path: '/meeting/:id',
      name: 'meeting',
      pageBuilder: (BuildContext context, GoRouterState state) => _transitionPage(
        state,
        MeetingPage(meetingId: state.pathParameters['id'] ?? ''),
      ),
    ),
    GoRoute(
      path: '/meeting/:id/transcript',
      name: 'transcript',
      // `extra` 携带来源页已加载的 [Meeting]，供转写页首帧直接渲染（消除闪烁）。
      pageBuilder: (BuildContext context, GoRouterState state) => _transitionPage(
        state,
        TranscriptPage(
          meetingId: state.pathParameters['id'] ?? '',
          initialMeeting: state.extra is Meeting ? state.extra! as Meeting : null,
        ),
      ),
    ),
    GoRoute(
      path: '/import',
      name: 'import',
      // 屏 14：选择文件 + 最近导入（压栈页，设计 §8.1）。
      pageBuilder: (BuildContext context, GoRouterState state) =>
          _pushPage(state, const ImportPage()),
    ),
    GoRoute(
      path: '/import/:id',
      name: 'importProcessing',
      // 屏 15：四步处理中（`extra` 可带首帧 [Meeting]，与转写页同约定）。
      pageBuilder: (BuildContext context, GoRouterState state) => _pushPage(
        state,
        ImportProcessingPage(
          meetingId: state.pathParameters['id'] ?? '',
          initialMeeting: state.extra is Meeting ? state.extra! as Meeting : null,
        ),
      ),
    ),
    GoRoute(
      path: '/data-export',
      name: 'dataExport',
      // 屏 05「数据库」点入：列出全部会议，支持勾选 + 单条 / 批量 / 全部导出
      // （压栈页，系统返回键回到设置页）。
      pageBuilder: (BuildContext context, GoRouterState state) =>
          _pushPage(state, const DataExportPage()),
    ),
    GoRoute(
      path: '/kb',
      name: 'kb',
      // 知识库问答：本地向量索引（纪要与逐字稿）+ 带来源引用的 RAG 问答（压栈页）。
      pageBuilder: (BuildContext context, GoRouterState state) =>
          _pushPage(state, const KbPage()),
    ),
    GoRoute(
      path: '/summary-prompt',
      name: 'summaryPrompt',
      // 「总结风格」：预置 3 个 + 自定义 N 个总结 Prompt，选其一下次总结生效
      // （压栈页，系统返回键回到设置页）。
      pageBuilder: (BuildContext context, GoRouterState state) =>
          _pushPage(state, const SummaryPromptPage()),
    ),
    GoRoute(
      path: '/summary-prompt/edit',
      name: 'summaryPromptEdit',
      // 新建/编辑 Prompt 的**全页编辑器**（用户要求弃用弹窗：键盘压缩溢出）；
      // extra 传 SummaryPrompt?（null = 新建）。
      pageBuilder: (BuildContext context, GoRouterState state) =>
          _pushPage(
            state,
            SummaryPromptEditPage(
              existing: state.extra is SummaryPrompt
                  ? state.extra! as SummaryPrompt
                  : null,
            ),
          ),
    ),
    if (kDebugMode) ...<RouteBase>[
      GoRoute(
        path: '/gallery',
        name: 'gallery',
        pageBuilder: (BuildContext context, GoRouterState state) => _transitionPage(
          state,
          GalleryScreen(onOpen: (String id) => context.push('/gallery/$id')),
        ),
      ),
      GoRoute(
        path: '/gallery/:id',
        name: 'galleryScreen',
        pageBuilder: (BuildContext context, GoRouterState state) => _transitionPage(
          state,
          GalleryScreenHost(
            screenId: state.pathParameters['id'] ?? 's01',
            onExit: () => context.canPop()
                ? context.pop()
                : context.go('/gallery'),
            onOpenScreen: (String id) => context.push('/gallery/$id'),
          ),
        ),
      ),
    ],
  ],
);

/// 页面过渡时长（全站统一）。
const Duration kPageTransitionDuration = Duration(milliseconds: 220);

/// Tab 根页过渡：**纯淡入**。
///
/// Tab 之间是平级关系，没有方向性，「淡入 + 上滑」会显得内容凭空挪动；
/// 平级切换只做透明度过渡（220ms）。
CustomTransitionPage<void> _tabPage(GoRouterState state, Widget child) =>
    CustomTransitionPage<void>(
      key: state.pageKey,
      child: AppBackHandler(child: child),
      transitionDuration: kPageTransitionDuration,
      reverseTransitionDuration: const Duration(milliseconds: 180),
      transitionsBuilder:
          (
            BuildContext context,
            Animation<double> animation,
            Animation<double> secondaryAnimation,
            Widget child,
          ) {
            final CurvedAnimation curved = CurvedAnimation(
              parent: animation,
              curve: Curves.easeOut,
              reverseCurve: Curves.easeIn,
            );
            return FadeTransition(opacity: curved, child: child);
          },
    );

/// 压栈页过渡：**右滑入 + 淡入**（iOS 导航直觉）。
///
/// - 进入：新页从右侧 8% 处滑入并淡入（easeOutCubic）；
/// - 返回：反向播放（easeInCubic，180ms）。
///
/// ⚠️ 不做「被覆盖页左移」的次级视差：真机实证（截图右缘黑带 36px =
/// 屏宽 × 2.96%，精确等于 3% 偏移量）——被覆盖页的 secondary 位移存在
/// 不复位风险，一旦滞留就露出 Navigator 黑底。主转场已足够表达层级。
CustomTransitionPage<void> _pushPage(GoRouterState state, Widget child) =>
    CustomTransitionPage<void>(
      key: state.pageKey,
      child: AppBackHandler(child: child),
      transitionDuration: kPageTransitionDuration,
      reverseTransitionDuration: const Duration(milliseconds: 180),
      transitionsBuilder:
          (
            BuildContext context,
            Animation<double> animation,
            Animation<double> secondaryAnimation,
            Widget child,
          ) {
            final CurvedAnimation curved = CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
              reverseCurve: Curves.easeInCubic,
            );
            return FadeTransition(
              opacity: curved,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0.08, 0),
                  end: Offset.zero,
                ).animate(curved),
                child: child,
              ),
            );
          },
    );

/// 兼容旧调用名（转写 / 纪要等压栈页统一走 [_pushPage]）。
CustomTransitionPage<void> _transitionPage(GoRouterState state, Widget child) =>
    _pushPage(state, child);

/// 系统返回键统一接管。
///
/// 行为（对齐用户要求「返回=回到上一步」）：
/// 1. 压栈页 → 在 pop 回调里**实时** `context.canPop()` 判定为 true →
///    主动 `context.pop()`（反向过渡播放，回到上一页）；
/// 2. 根页（无栈可弹）：非首页 → 回首页兜底（深链冷启动时转写页先退回纪要页）；
/// 3. 首页 → 第一次提示「再按一次退出应用」，窗口期内再次返回才退出。
///
/// 为什么 `canPop` 恒 false、在回调里实时判定：`canPop` 若在 build 时求值，
/// 被覆盖的根页可能因 Riverpod 重建拿到陈旧的 true，返回键会既不 pop 也不退出。
/// 恒 false + 实时判定让每次返回都拿到当下真实的栈状态。
class AppBackHandler extends ConsumerStatefulWidget {
  /// 构造返回接管层。
  const AppBackHandler({super.key, required this.child});

  /// 页面内容。
  final Widget child;

  @override
  ConsumerState<AppBackHandler> createState() => _AppBackHandlerState();
}

class _AppBackHandlerState extends ConsumerState<AppBackHandler> {
  /// 两次返回视为「退出」的时间窗口。
  static const Duration _exitWindow = Duration(milliseconds: 2200);

  DateTime? _lastBackAt;

  void _handleBack() {
    // ① 录音中按返回：提醒是否退出录音（与首页 ✕ 的确认一致），而不是
    //    走「双击退出 App」——录音是核心动作，误退代价高。
    final RecorderUiState recorder = ref.read(recorderProvider);
    if (recorder.isActive || recorder.phase == RecorderPhase.stopping) {
      _confirmExitRecording();
      return;
    }
    // ② 实时判定：压栈页 → 原生 pop（返回上一步）。
    if (context.canPop()) {
      context.pop();
      return;
    }
    final String current = GoRouterState.of(context).matchedLocation;
    if (current != '/' && current.isNotEmpty) {
      // 深链兜底：转写页直接冷启动时至少退回它的纪要页，而不是跳首页。
      final RegExpMatch? transcript =
          RegExp(r'^/meeting/([^/]+)/transcript').firstMatch(current);
      appRouter.go(transcript != null ? '/meeting/${transcript.group(1)}' : '/');
      return;
    }
    // ③ 首页（非录音）→ 双击退出。
    final DateTime now = DateTime.now();
    if (_lastBackAt != null && now.difference(_lastBackAt!) <= _exitWindow) {
      SystemNavigator.pop();
      return;
    }
    _lastBackAt = now;
    ref.read(toastProvider.notifier).show('再按一次退出应用', tone: ToastTone.info);
  }

  /// 录音中返回：弹「结束本次录音？」确认（与首页 ✕ 行为一致）。
  ///
  /// 取消 → 继续录音；确认「丢弃」→ 丢弃本次录音与转写。
  Future<void> _confirmExitRecording() async {
    final bool? discard = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('结束本次录音？'),
        content: const Text('选择「丢弃」会删除本次录音与已转写内容；选择「取消」继续录音。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('丢弃'),
          ),
        ],
      ),
    );
    if (discard == true) {
      await ref.read(recorderProvider.notifier).discard();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        _handleBack();
      },
      child: widget.child,
    );
  }
}
