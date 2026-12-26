/// 搜索框（HTML `.searchbar`）：高 48、圆角 999、白底卡片阴影。
///
/// 支持三态：
/// - 普通；
/// - 聚焦（2px 橙色描边，HTML `.searchbar.focus` / `#s10`）；
/// - 禁用（半透明，HTML `#s08 .searchbar`）。
library;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// 搜索框。
class SearchField extends StatelessWidget {
  /// 构造搜索框。
  const SearchField({
    super.key,
    required this.hintText,
    this.controller,
    this.focused = false,
    this.enabled = true,
    this.onChanged,
    this.onClear,
    this.focusNode,
    this.height = AppSpacing.searchBar,
    this.padding = const EdgeInsets.fromLTRB(
      AppSpacing.page,
      16,
      AppSpacing.page,
      0,
    ),
    this.compact = false,
  });

  /// 占位文案。
  final String hintText;

  /// 文本控制器（为空时展示纯静态外观）。
  final TextEditingController? controller;

  /// 是否显示为聚焦态（橙色描边）。
  final bool focused;

  /// 是否可用（false 时整体半透明且不可输入）。
  final bool enabled;

  /// 输入回调。
  final ValueChanged<String>? onChanged;

  /// 点击清除按钮回调（为空则不展示清除按钮）。
  final VoidCallback? onClear;

  /// 焦点节点（历史页紧凑搜索框用它判断输入来源，便于保持收起态）。
  final FocusNode? focusNode;

  /// 输入框高度（默认 [AppSpacing.searchBar]；历史页滚动收起后传更小值）。
  final double height;

  /// 外层留白（默认与页面左右边距对齐并在顶部留 16；嵌在紧凑行内时传零）。
  final EdgeInsetsGeometry padding;

  /// 紧凑形态（缩小圆角内边距与字号，用于滚动收起后的历史页）。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final Widget field = Container(
      height: height,
      padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 18),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        // 收起后的缩小输入框去掉阴影（平铺在页面底色上）。
        boxShadow: compact ? null : AppShadow.card,
        border: focused
            ? Border.all(color: AppColors.orange, width: 2)
            : null,
      ),
      child: Row(
        children: <Widget>[
          Icon(
            Icons.search_rounded,
            size: compact ? 16 : 17,
            color: enabled ? AppColors.faint : AppColors.disabled,
          ),
          SizedBox(width: compact ? 7 : 9),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              enabled: enabled,
              onChanged: onChanged,
              style: compact
                  ? AppTextStyles.input.copyWith(fontSize: 13)
                  : AppTextStyles.input,
              cursorColor: AppColors.orange,
              decoration: InputDecoration(
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                isCollapsed: true,
                contentPadding: EdgeInsets.zero,
                hintText: hintText,
                hintStyle: (compact
                        ? AppTextStyles.input.copyWith(fontSize: 13)
                        : AppTextStyles.input)
                    .copyWith(
                  color: enabled ? AppColors.faint : AppColors.disabled,
                ),
              ),
            ),
          ),
          if (onClear != null) ...<Widget>[
            const SizedBox(width: 8),
            GestureDetector(
              onTap: onClear,
              behavior: HitTestBehavior.opaque,
              child: SizedBox(
                width: compact ? 32 : 44,
                height: compact ? 32 : 44,
                child: Center(
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: const BoxDecoration(
                      color: Color(0xFFD9CDBF),
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: const Icon(Icons.close, size: 12, color: Colors.white),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );

    return Padding(
      padding: padding,
      child: Opacity(
        opacity: enabled ? 1 : 0.55,
        child: IgnorePointer(ignoring: !enabled, child: field),
      ),
    );
  }
}
