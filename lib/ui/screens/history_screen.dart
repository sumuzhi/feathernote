/// 屏 04 / 08 / 09 / 10：历史记录及其三个边界态（HTML `#s04` / `#s08` / `#s09` / `#s10`）。
library;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../widgets/app_button.dart';
import '../widgets/app_tab_bar.dart';
import '../widgets/empty_state.dart';
import '../widgets/filter_chips.dart';
import '../widgets/history_card.dart';
import '../widgets/progress_pill.dart';
import '../widgets/search_field.dart';
import 'screen_frame.dart';

/// 历史页变体。
enum HistoryVariant {
  /// 屏 04：普通列表。
  list,

  /// 屏 08：空态（搜索与筛选禁用）。
  empty,

  /// 屏 09：超长列表（分组 + 加载更多）。
  longList,

  /// 屏 10：搜索无结果。
  searchEmpty,
}

/// 历史记录页。
class HistoryScreen extends StatelessWidget {
  /// 构造历史页。
  const HistoryScreen({
    super.key,
    required this.variant,
    required this.filters,
    required this.selectedFilter,
    required this.onFilterChanged,
    required this.onFilterButton,
    required this.onTabTap,
    required this.onStartRecording,
    this.searchController,
    this.scrollController,
    this.searchHint = '搜索会议标题、纪要或待办…',
    this.onSearchChanged,
    this.onSearchClear,
    this.items = const <HistoryItemView>[],
    this.groups = const <HistoryGroupView>[],
    this.subtitle,
    this.sortLabel = '最近优先',
    this.onSort,
    this.loadMoreText,
    this.keyword,
    this.onClearFilters,
    this.onSearchAllTime,
    this.selectedTab = 1,
    this.compactHeaderLocked = false,
    this.compactSearchFocusNode,
  });

  /// 变体。
  final HistoryVariant variant;

  /// 过滤 chip。
  final List<FilterChipView> filters;

  /// 选中的过滤项。
  final int selectedFilter;

  /// 切换过滤项。
  final ValueChanged<int> onFilterChanged;

  /// 点击右上角筛选按钮。
  final VoidCallback onFilterButton;

  /// 底部 Tab 点击。
  final ValueChanged<int> onTabTap;

  /// 空态 CTA「开始第一次录音」。
  final VoidCallback onStartRecording;

  /// 搜索框控制器。
  final TextEditingController? searchController;

  /// 内容列表滚动控制器（页面用它恢复/缓存滚动位置）。
  final ScrollController? scrollController;

  /// 搜索占位文案。
  final String searchHint;

  /// 搜索输入回调。
  final ValueChanged<String>? onSearchChanged;

  /// 清除搜索。
  final VoidCallback? onSearchClear;

  /// 列表卡片（变体 list 使用）。
  final List<HistoryItemView> items;

  /// 分组卡片（变体 longList 使用）。
  final List<HistoryGroupView> groups;

  /// 标题下的副文案（屏 09「共 128 条 · 约 64 小时」）。
  final String? subtitle;

  /// 排序按钮文案。
  final String sortLabel;

  /// 点击排序按钮。
  final VoidCallback? onSort;

  /// 「正在加载更多」文案。
  final String? loadMoreText;

  /// 搜索关键词（屏 10 的空态文案用它）。
  final String? keyword;

  /// 屏 10「清空筛选条件」。
  final VoidCallback? onClearFilters;

  /// 屏 10「搜索全部时间」。
  final VoidCallback? onSearchAllTime;

  /// 选中 Tab（默认 1 = 历史）。
  final int selectedTab;

  /// 是否锁定收起态头部（收起态搜索过程中保持紧凑头部，避免回到顶部时
  /// 瞬间展开标题/完整搜索框造成闪烁与输入框失焦）。
  final bool compactHeaderLocked;

  /// 紧凑搜索框的焦点节点（用于判断输入是否来自收起态搜索框）。
  final FocusNode? compactSearchFocusNode;

  bool get _isEmpty => variant == HistoryVariant.empty;
  bool get _isSearchEmpty => variant == HistoryVariant.searchEmpty;

  static double _measureText(BuildContext context, String text, TextStyle style) {
    // Text 的生效样式 = DefaultTextStyle（Material 下为 bodyMedium，含行高）
    // 与显式 style 合并；不合并会低估实际行高，导致置顶头部高度不足。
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

  /// 标题块（历史记录 + 副标题 + 可选排序按钮）。
  Widget _buildTitleBlock(BuildContext context, {required bool showSort}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpacing.page, 14, AppSpacing.page, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                // 用户要求：标题缩小（原 pageTitle 34 → sectionTitle 20）。
                Text(
                  '历史记录',
                  style: AppTextStyles.sectionTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (subtitle != null) ...<Widget>[
                  const SizedBox(height: 5),
                  Text(
                    subtitle!,
                    style: AppTextStyles.meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
          // 用户要求：移除右上角筛选 icon（筛选 chips 仍保留在标题下方）。
          if (showSort && onSort != null) ...<Widget>[
            const SizedBox(width: 12),
            _SortButton(label: sortLabel, onTap: onSort!),
          ],
        ],
      ),
    );
  }

  Widget _buildSearchField() {
    return SearchField(
      hintText: _isEmpty ? '搜索会议标题或纪要内容…' : searchHint,
      controller: searchController,
      enabled: !_isEmpty,
      focused: _isSearchEmpty,
      onChanged: onSearchChanged,
      onClear: _isSearchEmpty ? onSearchClear : null,
    );
  }

  Widget _buildChips() {
    return FilterChipRow(
      items: filters,
      onTap: onFilterChanged,
      enabled: !_isEmpty,
    );
  }

  /// 紧凑行高度常量：上下各 12 留白 + 高 40 的筛选下拉 / 缩小搜索框。
  static const double _compactBarHeight = 40;
  static const double _compactRowExtent = 12 + _compactBarHeight + 12;

  /// 滚动收起后的缩小搜索框（去掉外层留白，高度/字号/图标同步缩小）。
  Widget _buildCompactSearchField() {
    final bool hasText = searchController?.text.isNotEmpty ?? false;
    return SearchField(
      hintText: _isEmpty ? '搜索会议标题或纪要内容…' : searchHint,
      controller: searchController,
      focusNode: compactSearchFocusNode,
      enabled: !_isEmpty,
      focused: _isSearchEmpty,
      onChanged: onSearchChanged,
      // 空结果清空按钮 / 收起态已有输入时展示清除按钮。
      onClear: (_isSearchEmpty || hasText) ? onSearchClear : null,
      height: _compactBarHeight,
      padding: EdgeInsets.zero,
      compact: true,
    );
  }

  /// 展开态筛选控件（输入框 + 一排 chips）。
  Widget _buildFullControls() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildSearchField(),
        _buildChips(),
      ],
    );
  }

  /// 滚动收起后的紧凑行：筛选条件下拉（左）+ 缩小输入框（右）。
  Widget _buildCompactHeaderRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        12,
        AppSpacing.page,
        12,
      ),
      child: Row(
        children: <Widget>[
          _FilterDropdown(
            filters: filters,
            selectedIndex: selectedFilter,
            onChanged: onFilterChanged,
          ),
          const SizedBox(width: 10),
          Expanded(child: _buildCompactSearchField()),
        ],
      ),
    );
  }

  /// 由滚动进度驱动的控件区：展开态（搜索 + chips）渐隐，
  /// 收起态（筛选下拉 + 缩小搜索框）渐显。
  Widget _buildCollapsingControls(
    BuildContext context,
    double progress,
    double height,
  ) {
    final double fullOpacity = (1 - progress * 1.8).clamp(0.0, 1.0);
    final double compactOpacity = ((progress - 0.4) / 0.6).clamp(0.0, 1.0);
    // 完全态 / 紧凑态只建当前可见的一套，避免重复输入框与残留语义节点。
    final bool showFull = progress < 0.56;
    final bool showCompact = progress > 0.30;
    return ClipRect(
      child: SizedBox(
        height: height,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: <Widget>[
            if (showFull)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  ignoring: progress > 0.4,
                  child: Opacity(opacity: fullOpacity, child: _buildFullControls()),
                ),
              ),
            if (showCompact)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  ignoring: progress < 0.5,
                  child: Opacity(
                    opacity: compactOpacity,
                    child: _buildCompactHeaderRow(),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isList =
        variant == HistoryVariant.list || variant == HistoryVariant.longList;
    final bool isSearchEmpty = variant == HistoryVariant.searchEmpty;
    final bool showSort = variant == HistoryVariant.longList && onSort != null;

    // 无记录空态：无搜索行为，保持静态头部（搜索与筛选禁用）。
    if (!isList && !isSearchEmpty) {
      return ScreenFrame(
        scrollable: false,
        scrollController: scrollController,
        tabIndex: selectedTab,
        onTabTap: onTabTap,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _buildTitleBlock(context, showSort: false),
            _buildSearchField(),
            _buildChips(),
            const SizedBox(height: 10),
            Expanded(child: _buildEmptyState(context)),
          ],
        ),
      );
    }

    // 滚动收起动画：
    // - 下滚时标题块随滚动缩小并淡出；
    // - 到达阈值后控件区吸附置顶，输入框缩小，筛选条件收为左侧下拉选择；
    // - 上滚反向还原。
    // 搜索无结果也走同一套置顶头部：收起态输入时从有结果切到空结果，
    // 头部与输入框元素不重建，避免整屏结构切换造成闪烁与失焦。
    final double titleTextHeight =
        _measureText(context, '历史记录', AppTextStyles.sectionTitle);
    final double subtitleHeight = subtitle == null
        ? 0
        : 5 + _measureText(context, subtitle!, AppTextStyles.meta);
    final double titleColumnHeight = titleTextHeight + subtitleHeight;
    final double titleRowHeight = showSort
        ? (titleColumnHeight > 40 ? titleColumnHeight : 40)
        : titleColumnHeight;
    final double titleExtent = 14 + titleRowHeight;
    final String sampleChip = filters.isEmpty ? '全部' : filters.first.label;
    final double chipHeight =
        _measureText(context, sampleChip, AppTextStyles.chip) + 16;
    // 展开态控件区：顶部 16 + 搜索框 48 + chips 上间距 15 + chip 高。
    final double fullControlsExtent =
        16 + AppSpacing.searchBar + 15 + chipHeight + 1;
    // 收起态搜索锁定：头部保持紧凑高度，即使滚动回到顶部也不展开。
    final bool lockedCompact = compactHeaderLocked;
    final double headerMaxExtent =
        lockedCompact ? _compactRowExtent : titleExtent + fullControlsExtent;

    return ScreenFrame(
      scrollable: false,
      tabIndex: selectedTab,
      onTabTap: onTabTap,
      body: CustomScrollView(
        controller: scrollController,
        slivers: <Widget>[
          SliverPersistentHeader(
            pinned: true,
            delegate: _HistoryHeaderDelegate(
              minExtent: _compactRowExtent,
              maxExtent: headerMaxExtent,
              titleExtent: titleExtent,
              titleChild: _buildTitleBlock(context, showSort: showSort),
              controlsBuilder: _buildCollapsingControls,
            ),
          ),
          if (isSearchEmpty)
            SliverPadding(
              padding: EdgeInsets.only(
                bottom: AppTabBar.reservedHeight(context) + 20,
              ),
              sliver: SliverToBoxAdapter(child: _buildEmptyState(context)),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.page,
                16,
                AppSpacing.page,
                // 底部留白 = TabBar 全保留高度 + 20 余量：
                // 修复最后一条记录被浮动底栏遮住一半。
                AppTabBar.reservedHeight(context) + 20,
              ),
              sliver: SliverToBoxAdapter(child: _buildList()),
            ),
        ],
      ),
    );
  }

  Widget _buildList() {
    if (variant == HistoryVariant.longList) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final HistoryGroupView group in groups) ...<Widget>[
            AppDayLabel(label: group.day),
            for (final HistoryItemView item in group.items) ...<Widget>[
              HistoryCard(item: item),
              if (item.cut && loadMoreText != null) AppLoadMore(text: loadMoreText!),
            ],
          ],
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final HistoryItemView item in items) HistoryCard(item: item),
      ],
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    if (_isEmpty) {
      return AppEmptyState(
        icon: Icons.mic_rounded,
        title: '还没有会议记录',
        description: '点下方按钮开始，第一段录音只需 3 秒上手',
        cta: AppEmptyCtaButton(
          label: '开始第一次录音',
          onTap: onStartRecording,
        ),
      );
    }
    return AppEmptyState(
      icon: Icons.search_off_rounded,
      title: '没有找到「${keyword ?? ''}」相关记录',
      description: '已搜索 128 条会议标题与纪要正文，换个词再试试',
      gray: true,
      titleSize: 18,
      topPadding: 96,
      actions: <Widget>[
        AppTextPillButton(
          label: '清空筛选条件',
          onTap: onClearFilters ?? () {},
        ),
        AppTextPillButton(
          label: '搜索全部时间',
          soft: true,
          onTap: onSearchAllTime ?? () {},
        ),
      ],
    );
  }
}

/// 日期分组视图。
class HistoryGroupView {
  /// 构造分组。
  const HistoryGroupView({required this.day, required this.items});

  /// 分组标题。
  final String day;

  /// 卡片。
  final List<HistoryItemView> items;
}

/// 历史页置顶头部：标题块随滚动缩小淡出，控件区吸附固定并按进度形态切换。
class _HistoryHeaderDelegate extends SliverPersistentHeaderDelegate {
  _HistoryHeaderDelegate({
    required this.titleChild,
    required this.controlsBuilder,
    required this.minExtent,
    required this.maxExtent,
    required this.titleExtent,
  });

  /// 标题块（随滚动缩放/淡出）。
  final Widget titleChild;

  /// 控件区构建器（展开：搜索 + chips → 收起：筛选下拉 + 缩小搜索框）。
  final Widget Function(BuildContext context, double progress, double height)
      controlsBuilder;

  /// 标题块原始高度（随滚动进度收缩到 0）。
  final double titleExtent;

  @override
  final double minExtent;

  @override
  final double maxExtent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final double range = maxExtent - minExtent;
    final double progress =
        range <= 0 ? 1.0 : (shrinkOffset / range).clamp(0.0, 1.0);
    final double currentHeight =
        maxExtent - shrinkOffset.clamp(0.0, range);
    final double titleHeight =
        (titleExtent * (1 - progress)).clamp(0.0, currentHeight);
    final double controlsHeight =
        (currentHeight - titleHeight).clamp(0.0, double.infinity);
    return ColoredBox(
      color: AppColors.bg,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SizedBox(
                height: titleHeight,
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    minHeight: 0,
                    maxHeight: double.infinity,
                    child: SizedBox(
                      width: constraints.maxWidth,
                      child: Transform.scale(
                        scale: 1 - 0.18 * progress,
                        alignment: Alignment.topLeft,
                        child: Opacity(
                          opacity: (1 - progress).clamp(0.0, 1.0),
                          child: titleChild,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: constraints.maxWidth,
                height: controlsHeight,
                child: controlsBuilder(context, progress, controlsHeight),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _HistoryHeaderDelegate oldDelegate) =>
      oldDelegate.minExtent != minExtent ||
      oldDelegate.maxExtent != maxExtent ||
      oldDelegate.titleExtent != titleExtent ||
      oldDelegate.titleChild != titleChild ||
      oldDelegate.controlsBuilder != controlsBuilder;
}

/// 筛选下拉选择（历史页滚动收起后置于输入框左侧）。
class _FilterDropdown extends StatelessWidget {
  const _FilterDropdown({
    required this.filters,
    required this.selectedIndex,
    required this.onChanged,
  });

  final List<FilterChipView> filters;
  final int selectedIndex;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final bool hasSelection =
        selectedIndex >= 0 && selectedIndex < filters.length;
    final String label = hasSelection ? filters[selectedIndex].label : '全部';
    final Widget pill = Semantics(
      button: true,
      label: '筛选条件：$label',
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          boxShadow: AppShadow.card,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              label,
              style: AppTextStyles.meta.copyWith(
                color: AppColors.ink,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 4),
            const Icon(
              Icons.expand_more_rounded,
              size: 16,
              color: AppColors.muted,
            ),
          ],
        ),
      ),
    );
    if (filters.isEmpty) return pill;
    return PopupMenuButton<int>(
      key: const ValueKey<String>('history-filter-dropdown'),
      tooltip: '',
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.under,
      color: AppColors.card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      onSelected: onChanged,
      itemBuilder: (BuildContext context) => <PopupMenuEntry<int>>[
        for (int i = 0; i < filters.length; i++)
          PopupMenuItem<int>(
            value: i,
            height: 40,
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    filters[i].label,
                    style: AppTextStyles.meta.copyWith(
                      color: i == selectedIndex ? AppColors.orange : AppColors.ink,
                      fontWeight:
                          i == selectedIndex ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
                if (i == selectedIndex)
                  const Icon(
                    Icons.check_rounded,
                    size: 16,
                    color: AppColors.orange,
                  ),
              ],
            ),
          ),
      ],
      child: pill,
    );
  }
}

class _SortButton extends StatelessWidget {
  const _SortButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            boxShadow: AppShadow.card,
          ),
          child: Row(
            children: <Widget>[
              Text(label, style: AppTextStyles.meta.copyWith(color: AppColors.ink)),
              const SizedBox(width: 5),
              const Icon(Icons.expand_more_rounded, size: 14, color: AppColors.muted),
            ],
          ),
        ),
      ),
    );
  }
}
