/// 知识库分块：把一场会议拆成可检索的文本块（纪要 + 逐字稿）。
///
/// 纯函数模块（不碰数据库 / 网络），便于单测。
/// - 纪要：按 Markdown 标题分节，超长节再按段落 / 句子滑窗切分（约 600 字）；
/// - 逐字稿：相邻片段按字数合并成窗口（约 480 字，最多 10 段），保留时间范围与说话人；
/// - 块的 `embedText` 前置「会议《标题》」以增强上下文（如「会议主题」类问题）。
library;

import '../../domain/meeting.dart';
import '../../domain/segment.dart';

/// 单块目标最大字符数（纪要 / 逐字稿各自阈值）。
const int kMinutesChunkMaxChars = 600;
const int kTranscriptChunkMaxChars = 480;

/// 逐字稿窗口最多合并的片段数。
const int kTranscriptChunkMaxSegments = 10;

/// 单个文本块（待落库 `kb_chunks`）。
class KbChunkDraft {
  /// 构造。
  const KbChunkDraft({
    required this.id,
    required this.meetingId,
    required this.source,
    required this.chunkIndex,
    required this.text,
    required this.embedText,
    this.startMs = 0,
    this.endMs = 0,
    this.speaker,
  });

  /// 块 ID：`<meetingId>#m<i>`（纪要）/ `<meetingId>#t<i>`（逐字稿）。
  final String id;

  /// 所属会议 ID。
  final String meetingId;

  /// 来源：`minutes` | `transcript`。
  final String source;

  /// 会议内顺位（同类内 0 起）。
  final int chunkIndex;

  /// 展示 / 引用文本（纪要小节正文或逐字稿窗口多行文本）。
  final String text;

  /// 向量化文本（前置会议标题）。
  final String embedText;

  /// 起始时间（毫秒；纪要为 0）。
  final int startMs;

  /// 结束时间（毫秒；纪要为 0）。
  final int endMs;

  /// 说话人（仅逐字稿窗口内为同一说话人时非空）。
  final String? speaker;
}

/// 会议内容哈希（FNV-1a 64 → 16 位十六进制）：标题 + 纪要 + 逐字稿任一变化即变。
///
/// 增量索引据此判断是否需要重建该会议的块与向量。
String kbContentHash(Meeting meeting) {
  final StringBuffer sb = StringBuffer();
  sb
    ..write(meeting.title)
    ..write('\u0001')
    ..write(meeting.minutesMd ?? '')
    ..write('\u0001');
  for (final TranscriptSegment seg in meeting.segments) {
    sb
      ..write(seg.segmentId)
      ..write('|')
      ..write(seg.speakerId)
      ..write('|')
      ..write(seg.speakerName ?? '')
      ..write('|')
      ..write(seg.startTime)
      ..write('|')
      ..write(seg.endTime)
      ..write('|')
      ..write(seg.text)
      ..write('\u0002');
  }
  // 双 32 位 FNV 组合成 64 位（避免 BigInt 开销）。
  int h1 = 0x811c9dc5;
  int h2 = 0x01000193 ^ 0x9e3779b9;
  for (final int c in sb.toString().codeUnits) {
    h1 ^= c;
    h1 = (h1 * 0x01000193) & 0xffffffff;
    h2 ^= (c + 17) & 0xffff;
    h2 = (h2 * 0x01000193) & 0xffffffff;
  }
  return h1.toRadixString(16).padLeft(8, '0') + h2.toRadixString(16).padLeft(8, '0');
}

/// 把一场会议切成文本块（纪要在前、逐字稿在后）。
List<KbChunkDraft> chunkMeeting(Meeting meeting) {
  final List<KbChunkDraft> chunks = <KbChunkDraft>[];
  final String title = meeting.title.trim();

  // ── 纪要 ──
  final String minutes = (meeting.minutesMd ?? '').trim();
  if (minutes.isNotEmpty) {
    final List<String> pieces = _chunkMinutes(minutes);
    for (int i = 0; i < pieces.length; i++) {
      final String text = pieces[i].trim();
      if (text.isEmpty) continue;
      chunks.add(KbChunkDraft(
        id: '${meeting.id}#m$i',
        meetingId: meeting.id,
        source: 'minutes',
        chunkIndex: i,
        text: text,
        embedText: _embedPrefix(title, text),
      ));
    }
  }

  // ── 逐字稿 ──
  final Map<String, String> speakerNames = <String, String>{
    for (final s in meeting.speakers) s.speakerId: s.name,
  };
  final List<TranscriptSegment> segments = meeting.segments
      .where((TranscriptSegment s) => s.text.trim().isNotEmpty)
      .toList()
    ..sort((TranscriptSegment a, TranscriptSegment b) {
      final int byTime = a.startTime.compareTo(b.startTime);
      if (byTime != 0) return byTime;
      return a.ordinal.compareTo(b.ordinal);
    });
  if (segments.isNotEmpty) {
    int chunkIndex = 0;
    List<TranscriptSegment> window = <TranscriptSegment>[];
    int charCount = 0;

    void flush() {
      if (window.isEmpty) return;
      final StringBuffer text = StringBuffer();
      for (int i = 0; i < window.length; i++) {
        final TranscriptSegment seg = window[i];
        final String name = _speakerNameOf(seg, speakerNames);
        if (i > 0) text.write('\n');
        text.write('$name：${seg.text.trim()}');
      }
      final String combined = text.toString();
      final bool singleSpeaker =
          window.every((TranscriptSegment s) => s.speakerId == window.first.speakerId);
      final String? speaker =
          singleSpeaker ? _speakerNameOf(window.first, speakerNames) : null;
      chunks.add(KbChunkDraft(
        id: '${meeting.id}#t$chunkIndex',
        meetingId: meeting.id,
        source: 'transcript',
        chunkIndex: chunkIndex,
        text: combined,
        embedText: _embedPrefix(title, combined),
        startMs: window.first.startTime,
        endMs: window.last.endTime,
        speaker: speaker,
      ));
      chunkIndex++;
      window = <TranscriptSegment>[];
      charCount = 0;
    }

    for (final TranscriptSegment seg in segments) {
      final String line = '${_speakerNameOf(seg, speakerNames)}：${seg.text.trim()}';
      final int nextLen = line.length + (window.isEmpty ? 0 : 1);
      if (window.isNotEmpty &&
          (charCount + nextLen > kTranscriptChunkMaxChars ||
              window.length >= kTranscriptChunkMaxSegments)) {
        flush();
      }
      window.add(seg);
      charCount += line.length + (window.length > 1 ? 1 : 0);
    }
    flush();
  }
  return chunks;
}

String _embedPrefix(String title, String text) {
  if (title.isEmpty) return text;
  return '会议《$title》\n$text';
}

String _speakerNameOf(TranscriptSegment seg, Map<String, String> speakerMap) {
  final String? named = seg.speakerName?.trim();
  if (named != null && named.isNotEmpty) return named;
  final String? fromMap = speakerMap[seg.speakerId];
  if (fromMap != null && fromMap.trim().isNotEmpty) return fromMap.trim();
  return seg.speakerId;
}

// ── 纪要分块 ──────────────────────────────────────────────────────────────

List<String> _chunkMinutes(String markdown) {
  final List<String> sections = <String>[];
  final List<String> lines = markdown.split(RegExp(r'\r?\n'));
  String heading = '';
  final StringBuffer body = StringBuffer();

  void flushSection() {
    final String content = body.toString().trim();
    if (heading.isEmpty && content.isEmpty) return;
    if (content.isEmpty) {
      sections.add(heading);
    } else if (heading.isEmpty) {
      sections.add(content);
    } else {
      sections.add('$heading\n$content');
    }
    body.clear();
  }

  for (final String raw in lines) {
    final String line = raw.trimRight();
    if (RegExp(r'^#{1,6}\s+').hasMatch(line.trimLeft())) {
      flushSection();
      heading = line.trim();
    } else {
      if (body.isNotEmpty) body.write('\n');
      body.write(line);
    }
  }
  flushSection();

  final List<String> out = <String>[];
  for (final String section in sections) {
    if (section.length <= kMinutesChunkMaxChars) {
      out.add(section);
    } else {
      out.addAll(_splitLongSection(section));
    }
  }
  return out.where((String s) => s.trim().isNotEmpty).toList(growable: false);
}

List<String> _splitLongSection(String section) {
  final List<String> lines = section.split('\n');
  final String heading = RegExp(r'^#{1,6}\s+').hasMatch(lines.first.trimLeft())
      ? lines.first.trim()
      : '';
  final String body = heading.isEmpty ? section : lines.skip(1).join('\n').trim();
  if (body.length <= kMinutesChunkMaxChars) return <String>[section];

  final List<String> paragraphs = body
      .split(RegExp(r'\n\s*\n'))
      .map((String p) => p.trim())
      .where((String p) => p.isNotEmpty)
      .toList(growable: false);
  final List<String> out = <String>[];
  final StringBuffer current = StringBuffer();

  void flush() {
    final String content = current.toString().trim();
    if (content.isEmpty) return;
    out.add(heading.isEmpty ? content : '$heading\n$content');
    current.clear();
  }

  for (final String para in paragraphs) {
    if (para.length > kMinutesChunkMaxChars) {
      flush();
      out.addAll(_sliceBySentence(heading, para));
      continue;
    }
    final int added = para.length + (current.isEmpty ? 0 : 2);
    if (current.isNotEmpty && current.length + added > kMinutesChunkMaxChars) {
      flush();
    }
    if (current.isNotEmpty) current.write('\n\n');
    current.write(para);
  }
  flush();
  return out.isEmpty ? <String>[section] : out;
}

/// 把超长段落按句末标点切窗（每窗 <= kMinutesChunkMaxChars，重叠约 60 字）。
List<String> _sliceBySentence(String heading, String para) {
  const int overlap = 60;
  final List<String> out = <String>[];
  int start = 0;
  while (start < para.length) {
    int end = (start + kMinutesChunkMaxChars).clamp(0, para.length);
    if (end < para.length) {
      // 尽量在句末/换行处截断（后半段内找）。
      final int floor = start + (kMinutesChunkMaxChars ~/ 2);
      int cut = -1;
      for (int i = end; i > floor; i--) {
        final String ch = para[i - 1];
        if (ch == '。' || ch == '！' || ch == '？' || ch == '；' || ch == '\n' || ch == '.') {
          cut = i;
          break;
        }
      }
      if (cut > 0) end = cut;
    }
    final String piece = para.substring(start, end).trim();
    if (piece.isNotEmpty) out.add(heading.isEmpty ? piece : '$heading\n$piece');
    if (end >= para.length) break;
    start = (end - overlap).clamp(0, para.length);
  }
  return out;
}
