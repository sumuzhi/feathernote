/// 历史记录筛选底部弹层：时间范围 / 类型 / 纪要状态 / 时长。
///
/// 半屏高度、内容可滚动；编辑草稿后点「应用筛选」回传，取消 / 下滑关闭不改动。
library;

import 'package:flutter/material.dart';

import '../../domain/history_filter.dart';
import '../theme/app_theme.dart';
import 'app_button.dart';

/// 弹出历史筛选弹层；应用返回新条件，关闭取消返回 null。
Future<HistoryFilter?> showHistoryFilterSheet(
  BuildContext context, {
  required HistoryFilter initial,
}) {
  return showModalBottomSheet<HistoryFilter>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(AppRadius.card),
      ),
    ),
    builder: (BuildContext context) => _HistoryFilterSheet(initial: initial),
  );
}

class _HistoryFilterSheet extends StatefulWidget {
  const _HistoryFilterSheet({required this.initial});

  final HistoryFilter initial;

  @override
  State<_HistoryFilterSheet> createState() => _HistoryFilterSheetState();
}

class _HistoryFilterSheetState extends State<_HistoryFilterSheet> {
  late HistoryFilter _draft;

  @override
  void initState() {
    super.initState();
    _draft = widget.initial;
  }

  Future<void> _pickCustomRange() async {
    final DateTime now = DateTime.now();
    final DateTime today = DateTime(now.year, now.month, now.day);
    final DateTimeRange initialRange = _draft.customStart != null &&
            _draft.customEnd != null
        ? DateTimeRange(start: _draft.customStart!, end: _draft.customEnd!)
        : DateTimeRange(
            start: DateTime(today.year, today.month, today.day - 6),
            end: today,
          );
    final DateTimeRange? picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(today.year - 5, 1, 1),
      lastDate: today,
      initialDateRange: initialRange,
      helpText: '选择时间范围',
      cancelText: '取消',
      saveText: '确定',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _draft = _draft.copyWith(
        timeRange: HistoryTimeRange.custom,
        customStart: DateTime(picked.start.year, picked.start.month, picked.start.day),
        customEnd: DateTime(picked.end.year, picked.end.month, picked.end.day),
      );
    });
  }

  void _selectTime(HistoryTimeRange range) {
    if (range == HistoryTimeRange.custom) {
      _pickCustomRange();
      return;
    }
    setState(() => _draft = _draft.copyWith(timeRange: range));
  }

  @override
  Widget build(BuildContext context) {
    final double sheetHeight = MediaQuery.sizeOf(context).height * 0.62;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: sheetHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const SizedBox(height: 10),
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.line,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: <Widget>[
                  Text('筛选', style: AppTextStyles.sectionTitle),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '按时间、类型、状态与时长组合筛选',
                      style: AppTextStyles.metaSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    _buildSection(
                      '时间范围',
                      <Widget>[
                        for (final (String label, HistoryTimeRange value)
                            in const <(String, HistoryTimeRange)>[
                          ('不限', HistoryTimeRange.all),
                          ('今天', HistoryTimeRange.today),
                          ('昨天', HistoryTimeRange.yesterday),
                          ('近 7 天', HistoryTimeRange.last7Days),
                          ('近 30 天', HistoryTimeRange.last30Days),
                          ('自定义', HistoryTimeRange.custom),
                        ])
                          _FilterOptionPill(
                            label: label,
                            selected: _draft.timeRange == value,
                            onTap: () => _selectTime(value),
                          ),
                      ],
                    ),
                    if (_draft.timeRange == HistoryTimeRange.custom &&
                        _draft.customStart != null &&
                        _draft.customEnd != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: GestureDetector(
                          key: const ValueKey<String>(
                            'history-filter-custom-range',
                          ),
                          onTap: _pickCustomRange,
                          behavior: HitTestBehavior.opaque,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.orangeSoft,
                              borderRadius: BorderRadius.circular(AppRadius.md),
                            ),
                            child: Row(
                              children: <Widget>[
                                const Icon(
                                  Icons.date_range_rounded,
                                  size: 16,
                                  color: AppColors.orange,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '${_formatDate(_draft.customStart!)} 至 '
                                    '${_formatDate(_draft.customEnd!)}',
                                    style: AppTextStyles.meta.copyWith(
                                      color: AppColors.orange,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const Icon(
                                  Icons.edit_outlined,
                                  size: 15,
                                  color: AppColors.orange,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    _buildSection(
                      '类型',
                      <Widget>[
                        for (final (String label, HistoryMeetingKind value)
                            in const <(String, HistoryMeetingKind)>[
                          ('不限', HistoryMeetingKind.all),
                          ('录音', HistoryMeetingKind.recorded),
                          ('导入', HistoryMeetingKind.imported),
                        ])
                          _FilterOptionPill(
                            label: label,
                            selected: _draft.kind == value,
                            onTap: () =>
                                setState(() => _draft = _draft.copyWith(kind: value)),
                          ),
                      ],
                    ),
                    _buildSection(
                      '纪要状态',
                      <Widget>[
                        for (final (String label, HistoryMinutesStatus value)
                            in const <(String, HistoryMinutesStatus)>[
                          ('不限', HistoryMinutesStatus.all),
                          ('已总结', HistoryMinutesStatus.summarized),
                          ('未总结', HistoryMinutesStatus.notSummarized),
                        ])
                          _FilterOptionPill(
                            label: label,
                            selected: _draft.minutesStatus == value,
                            onTap: () => setState(
                              () => _draft = _draft.copyWith(minutesStatus: value),
                            ),
                          ),
                      ],
                    ),
                    _buildSection(
                      '时长',
                      <Widget>[
                        for (final (String label, HistoryDurationRange value)
                            in const <(String, HistoryDurationRange)>[
                          ('不限', HistoryDurationRange.all),
                          ('15 分钟内', HistoryDurationRange.within15),
                          ('15–60 分钟', HistoryDurationRange.from15To60),
                          ('60 分钟以上', HistoryDurationRange.over60),
                        ])
                          _FilterOptionPill(
                            label: label,
                            selected: _draft.duration == value,
                            onTap: () => setState(
                              () => _draft = _draft.copyWith(duration: value),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const Divider(height: 1, color: AppColors.line),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
              child: Row(
                children: <Widget>[
                  TextButton(
                    key: const ValueKey<String>('history-filter-reset'),
                    onPressed: _draft.isDefault
                        ? null
                        : () => setState(() => _draft = const HistoryFilter()),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.muted,
                      disabledForegroundColor: AppColors.faint,
                      minimumSize: const Size(76, 48),
                    ),
                    child: const Text('重置'),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: AppPillButton(
                      label: _draft.isDefault ? '应用筛选' : '应用筛选（已选 ${_draft.activeCount} 项）',
                      height: 48,
                      onTap: () {
                        // 选了自定义但还没挑日期：先引导选日期再应用。
                        if (_draft.timeRange == HistoryTimeRange.custom &&
                            (_draft.customStart == null ||
                                _draft.customEnd == null)) {
                          _pickCustomRange();
                          return;
                        }
                        Navigator.of(context).pop(_draft);
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSection(String title, List<Widget> pills) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title,
            style: AppTextStyles.subHead.copyWith(color: AppColors.ink),
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: pills),
        ],
      ),
    );
  }

  static String _formatDate(DateTime date) {
    final String y = date.year.toString().padLeft(4, '0');
    final String m = date.month.toString().padLeft(2, '0');
    final String d = date.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
}

class _FilterOptionPill extends StatelessWidget {
  const _FilterOptionPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? AppColors.orange : AppColors.bg,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: selected ? null : Border.all(color: AppColors.line),
          ),
          child: Text(
            label,
            style: AppTextStyles.chip.copyWith(
              color: selected ? Colors.white : AppColors.muted,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
