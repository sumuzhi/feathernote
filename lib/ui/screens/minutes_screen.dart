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
class MinutesScreen extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final MeetingInfoCardMetrics cardMetrics = MeetingInfoCardMetrics.of(
      context,
      title: meetingTitle,
      meta: meetingMeta,
      badgeText: badgeText,
      hasTranscript: minutes.onOpenTranscript != null,
      hasToggle: onToggleHeaderCollapse != null,
    );
    final double headerMinExtent =
        headerCollapsed ? cardMetrics.collapsedExtent : cardMetrics.compactExtent;
    final double headerMaxExtent =
        headerCollapsed ? cardMetrics.collapsedExtent : cardMetrics.fullExtent;

    return ScreenFrame(
      // 顶栏固定；信息卡作为置顶 Sliver 随内容滚动收起，纪要卡内容在其下滚动。
      scrollable: false,
      bottomSpacer: 0,
      bottomCta: Row(
        children: <Widget>[
          Expanded(
            child: AppPillButton(label: '导出纪要', onTap: onExport, height: 44),
          ),
          const SizedBox(width: 12),
          AppCircleButton(
            icon: favorited ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
            onTap: onFavorite,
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
            subtitle: generatedAt,
            leadingIcon: Icons.close_rounded,
            onLeading: onClose,
            actionIcon: Icons.ios_share_rounded,
            onAction: onShare,
          ),
          Expanded(
            child: CustomScrollView(
              slivers: <Widget>[
                // 置顶信息卡：下滚时元信息渐隐、标题与转写入口缩小并收敛为图标；
                // 上滚反向还原（滚动位置由 Sliver 自身驱动）。
                SliverPersistentHeader(
                  pinned: true,
                  delegate: _MinutesHeaderDelegate(
                    minExtent: headerMinExtent,
                    maxExtent: headerMaxExtent,
                    builder: (double progress) => MeetingInfoCard(
                      title: meetingTitle,
                      meta: meetingMeta,
                      badgeText: badgeText,
                      // 「查看完整转写」入口（按参考图挂在顶部信息卡内）。
                      transcriptChars: minutes.transcriptChars,
                      onOpenTranscript: minutes.onOpenTranscript,
                      // 手动点击收起（旧能力保留）。
                      collapsed: headerCollapsed,
                      onToggleCollapse: onToggleHeaderCollapse,
                      collapseProgress: progress,
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (notice != null)
                        Container(
                          margin: const EdgeInsets.fromLTRB(
                            AppSpacing.page,
                            12,
                            AppSpacing.page,
                            0,
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          decoration: BoxDecoration(
                            color: AppColors.orangeSoft,
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                          child: Row(
                            children: <Widget>[
                              // 处理中展示转圈 + 文字呼吸动画；失败（带动作）展示重试按钮。
                              if (noticeProcessing || onNoticeAction == null) ...<Widget>[
                                const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: AppSpinner(size: 12),
                                ),
                                const SizedBox(width: 10),
                              ],
                              Expanded(
                                child: noticeProcessing
                                    ? _PulsingNoticeText(text: notice!)
                                    : Text(
                                        notice!,
                                        style: AppTextStyles.metaSmall.copyWith(
                                          color: AppColors.orange,
                                        ),
                                      ),
                              ),
                              if (onNoticeAction != null && noticeAction != null)
                                TextButton(
                                  onPressed: noticeActionBusy ? null : onNoticeAction,
                                  style: TextButton.styleFrom(
                                    foregroundColor: AppColors.orange,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    minimumSize: const Size(0, 30),
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  child: noticeActionBusy
                                      ? Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            const AppSpinner(size: 11),
                                            const SizedBox(width: 6),
                                            Text(
                                              noticeAction!,
                                              style: AppTextStyles.metaSmall.copyWith(
                                                color: AppColors.orange.withValues(alpha: 0.6),
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ],
                                        )
                                      : Text(
                                          noticeAction!,
                                          style: AppTextStyles.metaSmall.copyWith(
                                            color: AppColors.orange,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                ),
                            ],
                          ),
                        ),
                      // header 与内容区之间的固定间隔。
                      const SizedBox(height: 16),
                      MinutesCard(
                        view: minutes,
                        // 顶部间距由上方固定 SizedBox 提供，卡片自带 margin 归零。
                        margin: const EdgeInsets.fromLTRB(
                          AppSpacing.page,
                          0,
                          AppSpacing.page,
                          0,
                        ),
                      ),
                      // 底部留白避开 CTA：手势条 inset + CTA 高度 + 余量。
                      SizedBox(height: MediaQuery.viewPaddingOf(context).bottom + 100),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 纪要页顶部信息卡置顶 Sliver：随滚动吸附并折叠（滚动收起动画）。
class _MinutesHeaderDelegate extends SliverPersistentHeaderDelegate {
  _MinutesHeaderDelegate({
    required this.minExtent,
    required this.maxExtent,
    required this.builder,
  });

  @override
  final double minExtent;

  @override
  final double maxExtent;

  /// 按收起进度（0..1）构建信息卡。
  final Widget Function(double progress) builder;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final double range = maxExtent - minExtent;
    final double progress =
        range <= 0 ? 0.0 : (shrinkOffset / range).clamp(0.0, 1.0);
    final double currentExtent = maxExtent - shrinkOffset.clamp(0.0, range);
    return ColoredBox(
      color: AppColors.bg,
      child: SizedBox(
        height: currentExtent,
        child: builder(progress),
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _MinutesHeaderDelegate oldDelegate) =>
      oldDelegate.minExtent != minExtent ||
      oldDelegate.maxExtent != maxExtent ||
      oldDelegate.builder != builder;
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
