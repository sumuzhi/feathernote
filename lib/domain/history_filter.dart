/// 历史记录筛选条件（时间范围 / 类型 / 纪要状态 / 时长）。
///
/// 纯数据与判定逻辑放在 domain：页面按条件过滤列表，底部筛选弹层编辑草稿，
/// 缓存对象直接持有本类型（应用内切页保留）。
library;

import 'enums.dart';
import 'meeting.dart';

/// 时间范围。
enum HistoryTimeRange {
  /// 不限。
  all,

  /// 今天。
  today,

  /// 昨天。
  yesterday,

  /// 近 7 天（含今天）。
  last7Days,

  /// 近 30 天（含今天）。
  last30Days,

  /// 自定义起止日期（含首尾两天）。
  custom,
}

/// 会议类型（按来源区分）。
enum HistoryMeetingKind {
  /// 不限。
  all,

  /// 录音（麦克风实时采集）。
  recorded,

  /// 导入（上传音频 / 导入音视频）。
  imported,
}

/// 纪要状态。
enum HistoryMinutesStatus {
  /// 不限。
  all,

  /// 已总结（已有完整纪要）。
  summarized,

  /// 未总结（无纪要或仅残篇）。
  notSummarized,
}

/// 会议时长区间。
enum HistoryDurationRange {
  /// 不限。
  all,

  /// 15 分钟以内。
  within15,

  /// 15–60 分钟。
  from15To60,

  /// 60 分钟以上。
  over60,
}

/// 历史记录筛选条件。
class HistoryFilter {
  /// 构造筛选条件（默认全部不限）。
  const HistoryFilter({
    this.timeRange = HistoryTimeRange.all,
    this.customStart,
    this.customEnd,
    this.kind = HistoryMeetingKind.all,
    this.minutesStatus = HistoryMinutesStatus.all,
    this.duration = HistoryDurationRange.all,
  });

  /// 时间范围。
  final HistoryTimeRange timeRange;

  /// 自定义时间范围开始日期（仅 [timeRange] == custom 时有意义）。
  final DateTime? customStart;

  /// 自定义时间范围结束日期（仅 [timeRange] == custom 时有意义，含当天）。
  final DateTime? customEnd;

  /// 会议类型。
  final HistoryMeetingKind kind;

  /// 纪要状态。
  final HistoryMinutesStatus minutesStatus;

  /// 时长区间。
  final HistoryDurationRange duration;

  /// 是否未设置任何筛选（全部不限）。
  bool get isDefault =>
      timeRange == HistoryTimeRange.all &&
      kind == HistoryMeetingKind.all &&
      minutesStatus == HistoryMinutesStatus.all &&
      duration == HistoryDurationRange.all;

  /// 已启用的筛选项数量（用于筛选按钮高亮）。
  int get activeCount =>
      (timeRange == HistoryTimeRange.all ? 0 : 1) +
      (kind == HistoryMeetingKind.all ? 0 : 1) +
      (minutesStatus == HistoryMinutesStatus.all ? 0 : 1) +
      (duration == HistoryDurationRange.all ? 0 : 1);

  /// 复制并修改条件；切离自定义时间时自动清空自定义起止日期。
  HistoryFilter copyWith({
    HistoryTimeRange? timeRange,
    DateTime? customStart,
    DateTime? customEnd,
    HistoryMeetingKind? kind,
    HistoryMinutesStatus? minutesStatus,
    HistoryDurationRange? duration,
  }) {
    final HistoryTimeRange nextRange = timeRange ?? this.timeRange;
    final bool keepCustom = nextRange == HistoryTimeRange.custom;
    return HistoryFilter(
      timeRange: nextRange,
      customStart: keepCustom ? (customStart ?? this.customStart) : null,
      customEnd: keepCustom ? (customEnd ?? this.customEnd) : null,
      kind: kind ?? this.kind,
      minutesStatus: minutesStatus ?? this.minutesStatus,
      duration: duration ?? this.duration,
    );
  }

  /// 判断一条历史记录是否满足当前筛选条件。
  bool matches(MeetingSummary item, DateTime now) {
    if (!_matchTime(item.createdAt, now)) return false;
    if (kind == HistoryMeetingKind.recorded &&
        item.source != MeetingSource.microphone) {
      return false;
    }
    if (kind == HistoryMeetingKind.imported &&
        item.source == MeetingSource.microphone) {
      return false;
    }
    if (minutesStatus == HistoryMinutesStatus.summarized && !item.hasMinutes) {
      return false;
    }
    if (minutesStatus == HistoryMinutesStatus.notSummarized &&
        item.hasMinutes) {
      return false;
    }
    if (!_matchDuration(item.durationMs)) return false;
    return true;
  }

  bool _matchTime(DateTime createdAt, DateTime now) {
    if (timeRange == HistoryTimeRange.all) return true;
    final DateTime day = _dateOnly(createdAt);
    final DateTime today = _dateOnly(now);
    switch (timeRange) {
      case HistoryTimeRange.today:
        return day == today;
      case HistoryTimeRange.yesterday:
        return day == DateTime(today.year, today.month, today.day - 1);
      case HistoryTimeRange.last7Days:
        final DateTime start =
            DateTime(today.year, today.month, today.day - 6);
        return !day.isBefore(start) && !day.isAfter(today);
      case HistoryTimeRange.last30Days:
        final DateTime start =
            DateTime(today.year, today.month, today.day - 29);
        return !day.isBefore(start) && !day.isAfter(today);
      case HistoryTimeRange.custom:
        if (customStart == null || customEnd == null) return false;
        final DateTime start = _dateOnly(customStart!);
        final DateTime end = _dateOnly(customEnd!);
        return !day.isBefore(start) && !day.isAfter(end);
      case HistoryTimeRange.all:
        return true;
    }
  }

  bool _matchDuration(int durationMs) {
    const int minuteMs = 60 * 1000;
    return switch (duration) {
      HistoryDurationRange.all => true,
      HistoryDurationRange.within15 => durationMs <= 15 * minuteMs,
      HistoryDurationRange.from15To60 =>
        durationMs > 15 * minuteMs && durationMs <= 60 * minuteMs,
      HistoryDurationRange.over60 => durationMs > 60 * minuteMs,
    };
  }

  static DateTime _dateOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);
}
