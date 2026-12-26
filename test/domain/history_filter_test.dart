/// 领域单测：历史筛选条件判定（时间范围 / 类型 / 纪要状态 / 时长）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/domain/enums.dart';
import 'package:smart_minutes_flutter/domain/history_filter.dart';
import 'package:smart_minutes_flutter/domain/meeting.dart';

MeetingSummary _summary({
  required DateTime createdAt,
  int durationMs = 30 * 60 * 1000,
  MeetingSource source = MeetingSource.microphone,
  bool hasMinutes = true,
}) =>
    MeetingSummary(
      id: 'm',
      title: '会议',
      createdAt: createdAt,
      durationMs: durationMs,
      speakerCount: 2,
      status: MeetingStatus.minutesReady,
      finalizeStatus: FinalizeStatus.done,
      hasMinutes: hasMinutes,
      minutesPartial: false,
      source: source,
    );

void main() {
  final DateTime now = DateTime(2026, 9, 23, 10, 30);

  group('默认条件', () {
    test('全部不限：isDefault=true, activeCount=0, 不过滤任何记录', () {
      const HistoryFilter filter = HistoryFilter();
      expect(filter.isDefault, isTrue);
      expect(filter.activeCount, 0);
      expect(filter.matches(_summary(createdAt: DateTime(2020, 1, 1)), now), isTrue);
    });
  });

  group('时间范围', () {
    final MeetingSummary today = _summary(createdAt: DateTime(2026, 9, 23, 1));
    final MeetingSummary yesterday =
        _summary(createdAt: DateTime(2026, 9, 22, 23, 59));
    final MeetingSummary sixDaysAgo = _summary(createdAt: DateTime(2026, 9, 17, 12));
    final MeetingSummary sevenDaysAgo = _summary(createdAt: DateTime(2026, 9, 16, 12));
    final MeetingSummary twentyNineDaysAgo =
        _summary(createdAt: DateTime(2026, 8, 25, 12));
    final MeetingSummary thirtyDaysAgo = _summary(createdAt: DateTime(2026, 8, 24, 12));

    test('今天', () {
      const HistoryFilter filter = HistoryFilter(timeRange: HistoryTimeRange.today);
      expect(filter.matches(today, now), isTrue);
      expect(filter.matches(yesterday, now), isFalse);
    });

    test('昨天', () {
      const HistoryFilter filter =
          HistoryFilter(timeRange: HistoryTimeRange.yesterday);
      expect(filter.matches(yesterday, now), isTrue);
      expect(filter.matches(today, now), isFalse);
    });

    test('近 7 天（含今天，共 7 天）', () {
      const HistoryFilter filter =
          HistoryFilter(timeRange: HistoryTimeRange.last7Days);
      expect(filter.matches(today, now), isTrue);
      expect(filter.matches(sixDaysAgo, now), isTrue);
      expect(filter.matches(sevenDaysAgo, now), isFalse);
    });

    test('近 30 天（含今天，共 30 天）', () {
      const HistoryFilter filter =
          HistoryFilter(timeRange: HistoryTimeRange.last30Days);
      expect(filter.matches(twentyNineDaysAgo, now), isTrue);
      expect(filter.matches(thirtyDaysAgo, now), isFalse);
    });

    test('自定义区间含首尾两天，且忽略具体时刻', () {
      final HistoryFilter filter = HistoryFilter(
        timeRange: HistoryTimeRange.custom,
        customStart: DateTime(2026, 9, 17, 23, 59),
        customEnd: DateTime(2026, 9, 22, 0, 1),
      );
      expect(filter.matches(sixDaysAgo, now), isTrue);
      expect(filter.matches(yesterday, now), isTrue);
      expect(filter.matches(sevenDaysAgo, now), isFalse);
      expect(filter.matches(today, now), isFalse);
    });

    test('自定义区间缺日期时不命中任何记录', () {
      const HistoryFilter filter =
          HistoryFilter(timeRange: HistoryTimeRange.custom);
      expect(filter.matches(today, now), isFalse);
    });
  });

  group('类型', () {
    final MeetingSummary mic = _summary(
      createdAt: DateTime(2026, 9, 23),
      source: MeetingSource.microphone,
    );
    final MeetingSummary upload = _summary(
      createdAt: DateTime(2026, 9, 23),
      source: MeetingSource.upload,
    );
    final MeetingSummary imported = _summary(
      createdAt: DateTime(2026, 9, 23),
      source: MeetingSource.imported,
    );

    test('录音只匹配麦克风来源', () {
      const HistoryFilter filter = HistoryFilter(kind: HistoryMeetingKind.recorded);
      expect(filter.matches(mic, now), isTrue);
      expect(filter.matches(upload, now), isFalse);
      expect(filter.matches(imported, now), isFalse);
    });

    test('导入匹配上传 / 导入来源', () {
      const HistoryFilter filter = HistoryFilter(kind: HistoryMeetingKind.imported);
      expect(filter.matches(mic, now), isFalse);
      expect(filter.matches(upload, now), isTrue);
      expect(filter.matches(imported, now), isTrue);
    });
  });

  group('纪要状态', () {
    final MeetingSummary summarized =
        _summary(createdAt: DateTime(2026, 9, 23), hasMinutes: true);
    final MeetingSummary notSummarized =
        _summary(createdAt: DateTime(2026, 9, 23), hasMinutes: false);

    test('已总结 / 未总结互斥', () {
      const HistoryFilter done =
          HistoryFilter(minutesStatus: HistoryMinutesStatus.summarized);
      const HistoryFilter pending =
          HistoryFilter(minutesStatus: HistoryMinutesStatus.notSummarized);
      expect(done.matches(summarized, now), isTrue);
      expect(done.matches(notSummarized, now), isFalse);
      expect(pending.matches(summarized, now), isFalse);
      expect(pending.matches(notSummarized, now), isTrue);
    });
  });

  group('时长区间', () {
    const int minute = 60 * 1000;
    const HistoryFilter within15 =
        HistoryFilter(duration: HistoryDurationRange.within15);
    const HistoryFilter from15To60 =
        HistoryFilter(duration: HistoryDurationRange.from15To60);
    const HistoryFilter over60 = HistoryFilter(duration: HistoryDurationRange.over60);

    test('边界值归属', () {
      final DateTime at = DateTime(2026, 9, 23);
      expect(within15.matches(_summary(createdAt: at, durationMs: 15 * minute), now), isTrue);
      expect(within15.matches(_summary(createdAt: at, durationMs: 15 * minute + 1), now), isFalse);
      expect(from15To60.matches(_summary(createdAt: at, durationMs: 15 * minute + 1), now), isTrue);
      expect(from15To60.matches(_summary(createdAt: at, durationMs: 60 * minute), now), isTrue);
      expect(from15To60.matches(_summary(createdAt: at, durationMs: 60 * minute + 1), now), isFalse);
      expect(over60.matches(_summary(createdAt: at, durationMs: 60 * minute + 1), now), isTrue);
      expect(over60.matches(_summary(createdAt: at, durationMs: 60 * minute), now), isFalse);
    });

    test('多条件组合取交集', () {
      const HistoryFilter filter = HistoryFilter(
        timeRange: HistoryTimeRange.today,
        kind: HistoryMeetingKind.recorded,
        minutesStatus: HistoryMinutesStatus.summarized,
        duration: HistoryDurationRange.within15,
      );
      expect(filter.activeCount, 4);
      expect(filter.isDefault, isFalse);
      final DateTime at = DateTime(2026, 9, 23, 8);
      expect(
        filter.matches(
          _summary(createdAt: at, durationMs: 10 * minute),
          now,
        ),
        isTrue,
      );
      expect(
        filter.matches(
          _summary(createdAt: at, durationMs: 20 * minute),
          now,
        ),
        isFalse,
      );
      expect(
        filter.matches(
          _summary(
            createdAt: at,
            durationMs: 10 * minute,
            source: MeetingSource.imported,
          ),
          now,
        ),
        isFalse,
      );
    });
  });

  group('copyWith', () {
    test('切离自定义时间时清空自定义起止日期', () {
      final HistoryFilter custom = HistoryFilter(
        timeRange: HistoryTimeRange.custom,
        customStart: DateTime(2026, 9, 1),
        customEnd: DateTime(2026, 9, 10),
      );
      final HistoryFilter next = custom.copyWith(timeRange: HistoryTimeRange.today);
      expect(next.timeRange, HistoryTimeRange.today);
      expect(next.customStart, isNull);
      expect(next.customEnd, isNull);
    });

    test('保持自定义时间时保留起止日期，可替换其中一个字段', () {
      final HistoryFilter custom = HistoryFilter(
        timeRange: HistoryTimeRange.custom,
        customStart: DateTime(2026, 9, 1),
        customEnd: DateTime(2026, 9, 10),
      );
      final HistoryFilter same = custom.copyWith(kind: HistoryMeetingKind.imported);
      expect(same.customStart, DateTime(2026, 9, 1));
      expect(same.customEnd, DateTime(2026, 9, 10));

      final HistoryFilter edited =
          custom.copyWith(customStart: DateTime(2026, 9, 3));
      expect(edited.customStart, DateTime(2026, 9, 3));
      expect(edited.customEnd, DateTime(2026, 9, 10));
    });

    test('activeCount / isDefault 统计', () {
      const HistoryFilter filter = HistoryFilter(
        timeRange: HistoryTimeRange.yesterday,
        duration: HistoryDurationRange.over60,
      );
      expect(filter.activeCount, 2);
      expect(filter.isDefault, isFalse);
      expect(filter.copyWith(timeRange: HistoryTimeRange.all).activeCount, 1);
      expect(
        filter
            .copyWith(
              timeRange: HistoryTimeRange.all,
              duration: HistoryDurationRange.all,
            )
            .isDefault,
        isTrue,
      );
    });
  });
}
