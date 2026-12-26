/// 会议信息卡（HTML `#s03 .info` / `#s11 .info`）：标题 + 徽标 + 元信息。
///
/// 支持两种收起：
/// - 手动收起（[collapsed]）：点击信息卡收起为小号标题行，再点展开；
/// - 滚动收起（[collapseProgress]）：纪要页随内容向下滚动时，元信息渐隐、
///   标题与「查看完整转写」缩小，入口行收敛为纯图标；向上滚动反向还原。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'app_badge.dart';

/// 信息卡各形态高度（供 [MeetingInfoCard] 与置顶 Sliver 共用，保证像素对齐）。
class MeetingInfoCardMetrics {
  const MeetingInfoCardMetrics({
    required this.fullCardHeight,
    required this.fullExtent,
    required this.compactCardHeight,
    required this.compactExtent,
    required this.collapsedExtent,
  });

  /// 完整态卡片自身高度（不含顶部外边距）。
  final double fullCardHeight;

  /// 完整态总占位 = 顶部外边距 18 + 卡片高度。
  final double fullExtent;

  /// 紧凑态卡片自身高度（不含顶部外边距）。
  final double compactCardHeight;

  /// 紧凑态总占位 = 顶部外边距 6 + 卡片高度。
  final double compactExtent;

  /// 手动收起态总占位（小号标题行）。
  final double collapsedExtent;

  static double _textHeight(BuildContext context, String text, TextStyle style) {
    // Text 的生效样式 = DefaultTextStyle（Material 下为 bodyMedium，含行高）
    // 与显式 style 合并；不合并会低估实际行高（曾导致 Sliver 头部底边溢出）。
    final TextStyle effective = (Theme.of(context).textTheme.bodyMedium ?? const TextStyle())
        .merge(style);
    final TextPainter painter = TextPainter(
      text: TextSpan(text: text, style: effective),
      maxLines: 1,
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      ellipsis: '…',
    )..layout();
    return painter.height;
  }

  /// 按当前字体缩放实测文本高度，计算各形态占位。
  static MeetingInfoCardMetrics of(
    BuildContext context, {
    required String title,
    required String meta,
    required String badgeText,
    required bool hasTranscript,
    required bool hasToggle,
  }) {
    final double titleHeight = _textHeight(context, title, AppTextStyles.cardTitle);
    final double compactTitleHeight =
        _textHeight(context, title, AppTextStyles.itemTitle);
    final double badgeHeight =
        _textHeight(context, badgeText, AppTextStyles.badge) + 8;
    final double metaHeight = _textHeight(context, meta, AppTextStyles.meta);

    final double titleRowHeight = <double>[
      titleHeight,
      badgeHeight,
      if (hasToggle) 20,
    ].reduce(math.max);
    final double fullCardHeight =
        18 + titleRowHeight + 9 + metaHeight + (hasTranscript ? 12 + 41 : 0) + 18;

    final double compactRowHeight = <double>[
      compactTitleHeight,
      badgeHeight,
      if (hasTranscript) 32,
    ].reduce(math.max);
    final double compactCardHeight = 10 + compactRowHeight + 10;

    final double collapsedRowHeight =
        math.max(compactTitleHeight, hasToggle ? 20 : 0);
    final double collapsedCardHeight = 12 + collapsedRowHeight + 12;

    return MeetingInfoCardMetrics(
      fullCardHeight: fullCardHeight,
      fullExtent: 18 + fullCardHeight,
      compactCardHeight: compactCardHeight,
      compactExtent: 6 + compactCardHeight,
      collapsedExtent: 18 + collapsedCardHeight,
    );
  }
}

/// 会议信息卡。
class MeetingInfoCard extends StatelessWidget {
  /// 构造信息卡。
  const MeetingInfoCard({
    super.key,
    required this.title,
    required this.meta,
    this.badgeText = '已完成',
    this.badgeTone = AppBadgeTone.done,
    this.transcriptChars,
    this.onOpenTranscript,
    this.collapsed = false,
    this.onToggleCollapse,
    this.collapseProgress = 0.0,
  });

  /// 会议标题。
  final String title;

  /// 元信息（如「32 分钟 · 3 位说话人 · 今天 09:12」）。
  final String meta;

  /// 徽标文案。
  final String badgeText;

  /// 徽标语义。
  final AppBadgeTone badgeTone;

  /// 「查看完整转写」右侧字数（如「1,860 字 ›」）。
  ///
  /// 仅当 [onOpenTranscript] 非 null 时展示入口行（空态 / 生成中不出现死入口）。
  final String? transcriptChars;

  /// 点击「查看完整转写」。
  final VoidCallback? onOpenTranscript;

  /// 是否手动收起（true = 仅小号标题行）。
  final bool collapsed;

  /// 点击切换手动收起/展开（null = 不支持收缩，保持原静态形态）。
  final VoidCallback? onToggleCollapse;

  /// 滚动收起进度（0 = 完整展开，1 = 紧凑态：隐藏元信息、标题缩小、
  /// 转写入口仅剩图标）。由纪要页 Sliver 头部随滚动位置驱动。
  final double collapseProgress;

  BoxDecoration _decoration() => BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppRadius.card),
        boxShadow: AppShadow.card,
      );

  EdgeInsets get _margin => const EdgeInsets.fromLTRB(AppSpacing.page, 18, AppSpacing.page, 0);

  Widget _buildExpandedColumn({
    double metaOpacity = 1,
    double entryOpacity = 1,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Text(
                title,
                style: AppTextStyles.cardTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 12),
            AppBadge(text: badgeText, tone: badgeTone),
            // 收起入口提示（支持收缩时才显示）。
            if (onToggleCollapse != null) ...<Widget>[
              const SizedBox(width: 8),
              const Icon(
                Icons.keyboard_arrow_up_rounded,
                size: 20,
                color: AppColors.muted,
              ),
            ],
          ],
        ),
        const SizedBox(height: 9),
        Opacity(
          opacity: metaOpacity.clamp(0.0, 1.0),
          child: Text(
            meta,
            style: AppTextStyles.meta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (onOpenTranscript != null) ...<Widget>[
          const SizedBox(height: 12),
          Opacity(
            opacity: entryOpacity.clamp(0.0, 1.0),
            child: _TranscriptEntry(
              chars: transcriptChars ?? '',
              onTap: onOpenTranscript!,
            ),
          ),
        ],
      ],
    );
  }

  /// 滚动收起后的紧凑行：小号标题 + 徽标 + 纯图标转写入口（不展示 title / 字数）。
  Widget _buildCompactRow() {
    return Row(
      key: const ValueKey<String>('meeting-info-compact-row'),
      children: <Widget>[
        Expanded(
          child: Text(
            title,
            key: const ValueKey<String>('meeting-info-compact-title'),
            style: AppTextStyles.itemTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 10),
        AppBadge(text: badgeText, tone: badgeTone),
        if (onOpenTranscript != null) ...<Widget>[
          const SizedBox(width: 10),
          Semantics(
            button: true,
            label: '查看完整转写',
            child: GestureDetector(
              onTap: onOpenTranscript,
              behavior: HitTestBehavior.opaque,
              child: Container(
                key: const ValueKey<String>('meeting-info-compact-transcript'),
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: AppColors.orangeSoft,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                alignment: Alignment.center,
                child: const Icon(
                  Icons.description_rounded,
                  size: 18,
                  color: AppColors.orange,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildCollapsed() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onToggleCollapse,
      child: Container(
        margin: _margin,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        decoration: _decoration(),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                title,
                // 收起态用小一号的历史卡标题（17/w600），给内容区让空间。
                style: AppTextStyles.itemTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            const Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 20,
              color: AppColors.muted,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (collapsed) return _buildCollapsed();

    final double t = collapseProgress.clamp(0.0, 1.0);
    if (t <= 0) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        // 整卡点击收起；「查看完整转写」入口的内层 GestureDetector 命中优先，
        // 不会误触。onToggleCollapse 为 null（不支持收缩）时无响应。
        onTap: onToggleCollapse,
        child: AnimatedSize(
          duration: AppDuration.fade,
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: Container(
            margin: _margin,
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
            decoration: _decoration(),
            child: _buildExpandedColumn(),
          ),
        ),
      );
    }

    final MeetingInfoCardMetrics metrics = MeetingInfoCardMetrics.of(
      context,
      title: title,
      meta: meta,
      badgeText: badgeText,
      hasTranscript: onOpenTranscript != null,
      hasToggle: onToggleCollapse != null,
    );
    final double topMargin = 18 + (6 - 18) * t;
    final double cardHeight =
        metrics.fullCardHeight + (metrics.compactCardHeight - metrics.fullCardHeight) * t;
    final double fullOpacity = (1 - t * 1.25).clamp(0.0, 1.0);
    final double fullScale = 1 - 0.10 * t;
    final double compactOpacity = ((t - 0.35) / 0.65).clamp(0.0, 1.0);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onToggleCollapse,
      child: Padding(
        padding: EdgeInsets.fromLTRB(AppSpacing.page, topMargin, AppSpacing.page, 0),
        child: SizedBox(
          height: cardHeight,
          width: double.infinity,
          child: Container(
            decoration: _decoration(),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.card),
              child: Stack(
                children: <Widget>[
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      ignoring: fullOpacity <= 0.05,
                      child: Opacity(
                        opacity: fullOpacity,
                        child: Transform.scale(
                          scale: fullScale,
                          alignment: Alignment.topLeft,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
                            child: _buildExpandedColumn(
                              metaOpacity: (1 - t * 1.8).clamp(0.0, 1.0),
                              entryOpacity: (1 - t * 1.4).clamp(0.0, 1.0),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: IgnorePointer(
                      ignoring: compactOpacity <= 0.05,
                      child: Opacity(
                        opacity: compactOpacity,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                          child: Align(
                            alignment: Alignment.center,
                            child: _buildCompactRow(),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 「查看完整转写」入口行。
///
/// 视觉规格（对齐设计稿 CSS）：
/// `height: 41px; padding: 11px 14px; display: flex;
///  justify-content: space-between; align-items: center;`
class _TranscriptEntry extends StatelessWidget {
  const _TranscriptEntry({required this.chars, required this.onTap});

  final String chars;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        height: 41,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: AppColors.orangeSoft,
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        // 自适应：左组 Expanded（标题超长省略），字数右贴边；任意屏宽不溢出。
        // 垂直不用 padding 撑（41-11×2=19px 太紧，大字体下会纵向溢出），
        // 改用 alignment.center 垂直居中。
        alignment: Alignment.center,
        child: Row(
          children: <Widget>[
            Expanded(
              child: Row(
                children: <Widget>[
                  const Icon(
                    Icons.description_rounded,
                    size: 18,
                    color: AppColors.orange,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '查看完整转写',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.settingTitle,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              chars,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.meta.copyWith(color: AppColors.muted),
            ),
          ],
        ),
      ),
    );
  }
}
