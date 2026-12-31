/// 知识库分块：内容哈希、纪要按标题 / 长段切分、逐字稿滑窗合并。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/backend/kb/chunking.dart';
import 'package:smart_minutes_flutter/domain/enums.dart';
import 'package:smart_minutes_flutter/domain/meeting.dart';
import 'package:smart_minutes_flutter/domain/segment.dart';
import 'package:smart_minutes_flutter/domain/speaker.dart';

TranscriptSegment _seg(
  String meetingId,
  int index, {
  String speakerId = 'spk_1',
  String? speakerName,
  String? text,
  int? startMs,
}) {
  return TranscriptSegment(
    meetingId: meetingId,
    segmentId: 'seg_$index',
    ordinal: index,
    speakerId: speakerId,
    speakerName: speakerName,
    text: text ?? '第 $index 句内容',
    startTime: startMs ?? index * 3000,
    endTime: (startMs ?? index * 3000) + 3000,
    confidence: 0.9,
    seqStart: index * 10,
    seqEnd: index * 10 + 9,
  );
}

Meeting _meeting({
  String id = 'm1',
  String title = 'Q4 预算评审',
  String? minutes,
  List<TranscriptSegment> segments = const <TranscriptSegment>[],
  List<Speaker> speakers = const <Speaker>[],
}) {
  return Meeting(
    id: id,
    title: title,
    createdAt: DateTime.utc(2026, 10, 1),
    durationMs: 1800000,
    sampleRate: 16000,
    speakerCount: speakers.length,
    minutesMd: minutes,
    status: MeetingStatus.minutesReady,
    source: MeetingSource.microphone,
    finalizeStatus: FinalizeStatus.done,
    transcriptSource: TranscriptSource.filetrans,
    audioStatus: AudioStatus.done,
    audioBytes: 0,
    minutesPartial: false,
    segments: segments,
    speakers: speakers,
  );
}

void main() {
  group('kbContentHash', () {
    test('内容相同（不同实例）哈希一致', () {
      final Meeting a = _meeting(
        minutes: '# 结论\n\n预算追加',
        segments: <TranscriptSegment>[_seg('m1', 0)],
      );
      final Meeting b = _meeting(
        minutes: '# 结论\n\n预算追加',
        segments: <TranscriptSegment>[_seg('m1', 0)],
      );
      expect(kbContentHash(a), kbContentHash(b));
      expect(kbContentHash(a).length, 16);
    });

    test('标题 / 纪要 / 逐字稿任一变化哈希即变', () {
      final Meeting base = _meeting(minutes: '# 结论\n\n预算追加', segments: <TranscriptSegment>[_seg('m1', 0)]);
      final String h = kbContentHash(base);
      expect(kbContentHash(base.copyWith(title: '新标题')), isNot(h));
      expect(kbContentHash(base.copyWith(minutesMd: '# 结论\n\n预算追加 20%')), isNot(h));
      expect(
        kbContentHash(
          base.copyWith(segments: <TranscriptSegment>[_seg('m1', 0, text: '改过的句子')]),
        ),
        isNot(h),
      );
    });
  });

  group('chunkMeeting · 纪要', () {
    test('按 Markdown 标题分节，块 ID 为 <meetingId>#m<i>，embedText 带会议标题', () {
      final Meeting meeting = _meeting(
        minutes: '# 核心结论\n\n## 行动项\n\n- 张三负责接口联调\n\n## 风险\n\n- 排期紧张',
      );
      final List<KbChunkDraft> chunks = chunkMeeting(meeting);
      expect(
        chunks.map((KbChunkDraft c) => c.id).toList(),
        <String>['m1#m0', 'm1#m1', 'm1#m2'],
      );
      expect(chunks.every((KbChunkDraft c) => c.source == 'minutes'), isTrue);
      expect(chunks[0].text, '# 核心结论');
      expect(chunks[1].text, contains('行动项'));
      expect(chunks[1].text, contains('接口联调'));
      expect(chunks[2].text, contains('风险'));
      expect(chunks[2].text, contains('排期紧张'));
      expect(chunks[0].embedText, startsWith('会议《Q4 预算评审》\n'));
      expect(chunks[1].chunkIndex, 1);
    });

    test('超长小节按句末切窗，每块 <= 阈值 + 标题，且都保留小节标题', () {
      const String sentence = '这是一句用于测试超长小节切分的中文句子，内容需要足够长才能触发滑窗。';
      final String body = List<String>.generate(30, (int i) => '$sentence$i').join();      final Meeting meeting = _meeting(minutes: '## 详细讨论\n\n$body');
      final List<KbChunkDraft> chunks = chunkMeeting(meeting);
      expect(chunks.length, greaterThan(1));
      for (final KbChunkDraft chunk in chunks) {
        expect(chunk.text, startsWith('## 详细讨论\n'));
        expect(chunk.text.length, lessThanOrEqualTo(kMinutesChunkMaxChars + 12));
      }
      // 切窗应有重叠（首尾句被覆盖）。
      expect(chunks.first.text, contains('${sentence}0'));
    });

    test('无纪要且无逐字稿的会议产生 0 块', () {
      expect(chunkMeeting(_meeting()), isEmpty);
    });
  });

  group('chunkMeeting · 逐字稿', () {
    test('相邻片段合并为窗口，保留时间范围，多说话人时 speaker 为空', () {
      final Meeting meeting = _meeting(
        segments: <TranscriptSegment>[
          _seg('m1', 0, speakerId: 'spk_1', speakerName: '张三', text: '预算需要追加', startMs: 0),
          _seg('m1', 1, speakerId: 'spk_2', speakerName: '李四', text: '同意追加', startMs: 3000),
        ],
      );
      final List<KbChunkDraft> chunks = chunkMeeting(meeting);
      expect(chunks.length, 1);
      final KbChunkDraft chunk = chunks.first;
      expect(chunk.id, 'm1#t0');
      expect(chunk.source, 'transcript');
      expect(chunk.text, '张三：预算需要追加\n李四：同意追加');
      expect(chunk.startMs, 0);
      expect(chunk.endMs, 6000);
      expect(chunk.speaker, isNull);
      expect(chunk.embedText, contains('会议《Q4 预算评审》'));
    });

    test('单一说话人窗口填 speaker；说话人名可从 speakers 表回填', () {
      final Meeting meeting = _meeting(
        speakers: const <Speaker>[
          Speaker(meetingId: 'm1', speakerId: 'spk_1', name: '王五', colorIndex: 0, firstSeenMs: 0),
        ],
        segments: <TranscriptSegment>[
          _seg('m1', 0, speakerId: 'spk_1', text: '第一句'),
          _seg('m1', 1, speakerId: 'spk_1', text: '第二句'),
        ],
      );
      final List<KbChunkDraft> chunks = chunkMeeting(meeting);
      expect(chunks.length, 1);
      expect(chunks.first.speaker, '王五');
      expect(chunks.first.text, '王五：第一句\n王五：第二句');
    });

    test('超过 10 段或 480 字时拆成多个窗口', () {
      final Meeting many = _meeting(
        segments: <TranscriptSegment>[
          for (int i = 0; i < 12; i++) _seg('m1', i, speakerName: '张三'),
        ],
      );
      final List<KbChunkDraft> chunks = chunkMeeting(many);
      expect(chunks.length, 2);
      expect(chunks[0].id, 'm1#t0');
      expect(chunks[1].id, 'm1#t1');
      expect(chunks[0].text.split('\n').length, kTranscriptChunkMaxSegments);
      expect(chunks[1].text.split('\n').length, 2);

      final String longLine = '长' * 200;
      final Meeting longText = _meeting(
        segments: <TranscriptSegment>[
          _seg('m1', 0, speakerName: '张三', text: longLine),
          _seg('m1', 1, speakerName: '张三', text: longLine),
          _seg('m1', 2, speakerName: '张三', text: longLine),
        ],
      );
      final List<KbChunkDraft> longChunks = chunkMeeting(longText);
      expect(longChunks.length, greaterThanOrEqualTo(2));
    });

    test('片段按时间排序，空文本片段被忽略', () {
      final Meeting meeting = _meeting(
        segments: <TranscriptSegment>[
          _seg('m1', 1, speakerName: '张三', text: '后说', startMs: 6000),
          _seg('m1', 0, speakerName: '张三', text: '先说', startMs: 0),
          _seg('m1', 2, speakerName: '张三', text: '   ', startMs: 1000),
        ],
      );
      final List<KbChunkDraft> chunks = chunkMeeting(meeting);
      expect(chunks.length, 1);
      expect(chunks.first.text.indexOf('先说'), lessThan(chunks.first.text.indexOf('后说')));
      expect(chunks.first.text, isNot(contains('：   ')));
    });
  });
}
