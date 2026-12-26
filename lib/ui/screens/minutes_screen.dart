/// 屏 03 / 11：AI 会议纪要（HTML `#s03` / `#s11`）。
///
/// 两屏共用布局；屏 11 的差异（「内容较长」标签、摘要折叠入口、分节「共 N 条 /
/// 查看全部 N 条」）全部由 [MinutesView] 数据驱动。
library;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../widgets/app_button.dart';
import '../widgets/app_top_bar.dart';
import '../widgets/meeting_info_card.dart';
import '../widgets/minutes_card.dart';
import '../widgets/progress_pill.dart';
import 'screen_frame.dart';

/// 纪要页。
class MinutesScreen extends StatefulWidget {
  /// 构造纪要页。
  const MinutesScreen({
    super.key,
    required this.generatedAt,
    required this.meetingTitle,
    required this.meetingMeta,
    required this.badgeText,
    required this.minutes,
    required this.onClose,
    required this.onShare,
    required this.onExport,
    required this.onFavorite,
    this.favorited = false,
    this.notice,
    this.noticeAction,
    this.onNoticeAction,
    this.noticeActionBusy = false,
    this.noticeProcessing = false,
    this.headerCollapsed = false,
    this.onToggleHeaderCollapse,
  });

  /// 顶栏副标题（「生成于 12:47」）。
  final String generatedAt;

  /// 会议标题。
  final String meetingTitle;

  /// 会议元信息。
  final String meetingMeta;

  /// 信息卡徽标文案。
  final String badgeText;

  /// 纪要内容。
  final MinutesView minutes;

  /// 关闭。
  final VoidCallback onClose;

  /// 分享。
  final VoidCallback onShare;

  /// 导出纪要。
  final VoidCallback onExport;

  /// 收藏 / 取消收藏。
  final VoidCallback onFavorite;

  /// 是否已收藏。
  final bool favorited;

  /// 信息卡是否收起（true = 仅小号标题行，给纪要内容让空间）。
  final bool headerCollapsed;

  /// 点击信息卡切换收起/展开（null = 不支持收缩，如设计稿目录页）。
  final VoidCallback? onToggleHeaderCollapse;

  /// 顶部提示（如「终稿处理中 · 完成后自动刷新纪要」）。
  final String? notice;

  /// 提示条动作文案（如「重试」；为 null 时提示条展示转圈）。
  final String? noticeAction;

  /// 提示条动作回调（为 null 时提示条展示转圈）。
  final VoidCallback? onNoticeAction;

  /// 动作按钮忙碌态（true = 按钮转圈并禁点，给「已受理」的即时反馈）。
  final bool noticeActionBusy;

  /// 提示条是否为「处理中」状态（转圈 + 文字呼吸动画，如「终稿处理中」）。
  final bool noticeProcessing;

  @override
  State<MinutesScreen> createState() => _MinutesScreenState();
}

class _MinutesScreenState extends State<MinutesScreen> {
  /// 纪要内容滚动控制器：驱动信息卡收起进度（标题/元信息随滚动收敛）。
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  /// 信息卡与内容区之间的固定间隔（滚动收起后仍保留，露出页面底色）。
  static const double _headerContentGap = 12;

  Widget _buildHeader(BuildContext context, MeetingInfoCardMetrics metrics) {
    if (widget.headerCollapsed) {
      return MeetingInfoCard(
        title: widget.meetingTitle,
        meta: widget.meetingMeta,
        badgeText: widget.badgeText,
        transcriptChars: widget.minutes.transcriptChars,
        onOpenTranscript: widget.minutes.onOpenTranscript,
        collapsed: true,
        onToggleCollapse: widget.onToggleHeaderCollapse,
      );
    }
    final double range = metrics.fullExtent - metrics.compactExtent;
    return AnimatedBuilder(
      animation: _scrollController,
      builder: (BuildContext context, Widget? _) {
        final double offset =
            _scrollController.hasClients ? _scrollController.offset : 0.0;
        final double progress =
            range <= 0 ? 0.0 : (offset / range).clamp(0.0, 1.0);
        return MeetingInfoCard(
          title: widget.meetingTitle,
          meta: widget.meetingMeta,
          badgeText: widget.badgeText,
          // 「查看完整转写」入口（按参考图挂在顶部信息卡内）。
          transcriptChars: widget.minutes.transcriptChars,
          onOpenTranscript: widget.minutes.onOpenTranscript,
          // 手动点击收起（旧能力保留）。
          onToggleCollapse: widget.onToggleHeaderCollapse,
          collapseProgress: progress,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final MeetingInfoCardMetrics cardMetrics = MeetingInfoCardMetrics.of(
      context,
      title: widget.meetingTitle,
      meta: widget.meetingMeta,
      badgeText: widget.badgeText,
      hasTranscript: widget.minutes.onOpenTranscript != null,
      hasToggle: widget.onToggleHeaderCollapse != null,
    );

    return ScreenFrame(
      // 顶栏固定；信息卡随内容滚动收起，内容区为顶部圆角的独立卡片面板。
      scrollable: false,
      bottomSpacer: 0,
      bottomCta: Row(
        children: <Widget>[
          Expanded(
            child: AppPillButton(
              label: '导出纪要',
              onTap: widget.onExport,
              height: 44,
            ),
          ),
          const SizedBox(width: 12),
          AppCircleButton(
            icon: widget.favorited
                ? Icons.bookmark_rounded
                : Icons.bookmark_border_rounded,
            onTap: widget.onFavorite,
            tooltip: '收藏',
            size: 44,
            iconSize: 17,
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppTopBar(
            title: '会议纪要',
            subtitle: widget.generatedAt,
            leadingIcon: Icons.close_rounded,
            onLeading: widget.onClose,
            actionIcon: Icons.ios_share_rounded,
            onAction: widget.onShare,
          ),
          // 信息卡高度随滚动进度自然收缩（展开 → 紧凑）。
          _buildHeader(context, cardMetrics),
          // 滚动后信息卡与内容面板之间仍保留的间隙。
          const SizedBox(height: _headerContentGap),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.page),
              child: Container(
                key: const ValueKey<String>('minutes-content-sheet'),
                decoration: const BoxDecoration(
                  color: AppColors.card,
                  borderRadius: BorderRadius.vertical(
                    top: Radius.circular(AppRadius.card),
                  ),
                  boxShadow: AppShadow.card,
                ),
                child: ClipRRect(
                  key: const ValueKey<String>('minutes-content-clip'),
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(AppRadius.card),
                  ),
                  child: CustomScrollView(
                    controller: _scrollController,
                    slivers: <Widget>[
                      SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            if (widget.notice != null)
                              Container(
                                margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 12,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.orangeSoft,
                                  borderRadius: BorderRadius.circular(AppRadius.md),
                                ),
                                child: Row(
                                  children: <Widget>[
                                    // 处理中展示转圈 + 文字呼吸动画；失败（带动作）展示重试按钮。
                                    if (widget.noticeProcessing ||
                                        widget.onNoticeAction == null) ...<Widget>[
                                      const SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: AppSpinner(size: 12),
                                      ),
                                      const SizedBox(width: 10),
                                    ],
                                    Expanded(
                                      child: widget.noticeProcessing
                                          ? _PulsingNoticeText(text: widget.notice!)
                                          : Text(
                                              widget.notice!,
                                              style: AppTextStyles.metaSmall.copyWith(
                                                color: AppColors.orange,
                                              ),
                                            ),
                                    ),
                                    if (widget.onNoticeAction != null &&
                                        widget.noticeAction != null)
                                      TextButton(
                                        onPressed: widget.noticeActionBusy
                                            ? null
                                            : widget.onNoticeAction,
                                        style: TextButton.styleFrom(
                                          foregroundColor: AppColors.orange,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 4,
                                          ),
                                          minimumSize: const Size(0, 30),
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                        ),
                                        child: widget.noticeActionBusy
                                            ? Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: <Widget>[
                                                  const AppSpinner(size: 11),
                                                  const SizedBox(width: 6),
                                                  Text(
                                                    widget.noticeAction!,
                                                    style: AppTextStyles.metaSmall
                                                        .copyWith(
                                                      color: AppColors.orange
                                                          .withValues(alpha: 0.6),
                                                      fontWeight: FontWeight.w600,
                                                    ),
                                                  ),
                                                ],
                                              )
                                            : Text(
                                                widget.noticeAction!,
                                                style: AppTextStyles.metaSmall
                                                    .copyWith(
                                                  color: AppColors.orange,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                      ),
                                  ],
                                ),
                              ),
                            // 内容面板自身即为卡片（圆角顶部由外层 ClipRRect 裁切）。
                            MinutesCard(view: widget.minutes, flat: true),
                            // 底部留白避开 CTA：手势条 inset + CTA 高度 + 余量。
                            SizedBox(
                              height:
                                  MediaQuery.viewPaddingOf(context).bottom + 100,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 处理中提示文字：透明度 1.0 ↔ 0.45 呼吸动画（系统开启减弱动态效果时静态展示）。
class _PulsingNoticeText extends StatefulWidget {
  const _PulsingNoticeText({required this.text});

  final String text;

  @override
  State<_PulsingNoticeText> createState() => _PulsingNoticeTextState();
}

class _PulsingNoticeTextState extends State<_PulsingNoticeText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacity;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    _opacity = Tween<double>(begin: 1.0, end: 0.45).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduceMotion) {
      _controller.stop();
      _controller.value = 0;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _opacity,
      child: Text(
        widget.text,
        style: AppTextStyles.metaSmall.copyWith(color: AppColors.orange),
      ),
    );
  }
}
