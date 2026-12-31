/// 本地向量库的存储访问层（`kb_chunks` / `kb_vectors` / `kb_meeting_index`）。
///
/// 三张表未纳入 drift 的生成表类（DDL 以 `schema.dart` 为准），这里用
/// `customSelect` / `customStatement` 直接读写；写操作走事务，保证
/// 「块 + 向量 + 索引状态」原子替换（不会出现半截索引）。
library;

import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../storage/app_database.dart';
import 'chunking.dart';
import 'embedding.dart' show kLocalHashModelId;
import 'vector_math.dart';

/// 一条已入库的分块（`kb_chunks` 行）。
class KbChunkRecord {
  /// 构造。
  const KbChunkRecord({
    required this.id,
    required this.meetingId,
    required this.source,
    required this.chunkIndex,
    required this.text,
    this.startMs = 0,
    this.endMs = 0,
    this.speaker,
  });

  /// 块 ID（`<meetingId>#m<i>` 纪要 / `<meetingId>#t<i>` 逐字稿）。
  final String id;

  /// 所属会议 ID。
  final String meetingId;

  /// 来源：`minutes` | `transcript`。
  final String source;

  /// 会议内顺位。
  final int chunkIndex;

  /// 展示 / 引用文本。
  final String text;

  /// 起始时间（毫秒）。
  final int startMs;

  /// 结束时间（毫秒）。
  final int endMs;

  /// 说话人（逐字稿窗口单一说话人时非空）。
  final String? speaker;

  /// 是否来自纪要。
  bool get fromMinutes => source == 'minutes';
}

/// 待写入的一条向量。
class KbVectorWrite {
  /// 构造。
  const KbVectorWrite({
    required this.chunkId,
    required this.model,
    required this.vector,
  });

  /// 所属块 ID。
  final String chunkId;

  /// 模型命名空间（`local-hash-v1` / `text-embedding-v4` …）。
  final String model;

  /// 向量（检索前会自动归一化，调用方无需重复归一化）。
  final Float32List vector;
}

/// 一条已入库的向量（检索用，带所属分块）。
class KbVectorRecord {
  /// 构造。
  const KbVectorRecord({
    required this.chunk,
    required this.model,
    required this.vector,
  });

  /// 所属分块。
  final KbChunkRecord chunk;

  /// 模型命名空间。
  final String model;

  /// 向量。
  final Float32List vector;
}

/// 逐会议索引状态（`kb_meeting_index` 行）。
class KbMeetingIndexRecord {
  /// 构造。
  const KbMeetingIndexRecord({
    required this.meetingId,
    required this.contentHash,
    required this.chunkCount,
    required this.updatedAt,
    this.semanticModel,
  });

  /// 会议 ID。
  final String meetingId;

  /// 上次索引时的内容哈希（[kbContentHash]）。
  final String contentHash;

  /// 语义向量已就位时的模型名（null = 仅有本地哈希向量）。
  final String? semanticModel;

  /// 该会议的块数。
  final int chunkCount;

  /// 更新时间（UTC ISO8601）。
  final String updatedAt;
}

/// 知识库索引统计（知识库页展示）。
class KbIndexStats {
  /// 构造。
  const KbIndexStats({
    required this.meetingCount,
    required this.indexedMeetings,
    required this.semanticMeetings,
    required this.chunkCount,
    required this.vectorCount,
    this.semanticModel,
    this.localModel = kLocalHashModelId,
  });

  /// 会议总数。
  final int meetingCount;

  /// 已建索引的会议数。
  final int indexedMeetings;

  /// 语义向量已就位的会议数（当前语义模型）。
  final int semanticMeetings;

  /// 分块总数。
  final int chunkCount;

  /// 向量总条数（含各模型）。
  final int vectorCount;

  /// 当前语义模型名（null = 未配置语义嵌入，仅本地哈希）。
  final String? semanticModel;

  /// 本地哈希模型名。
  final String localModel;

  /// 尚未索引的会议数。
  int get pendingMeetings => (meetingCount - indexedMeetings).clamp(0, meetingCount);

  /// 是否还有需要补齐的索引工作。
  bool get hasPendingWork =>
      pendingMeetings > 0 || (semanticModel != null && semanticMeetings < indexedMeetings);
}

/// 知识库存储访问。
class KbStore {
  /// 构造。
  KbStore(this.db);

  /// 主数据库。
  final AppDatabase db;

  /// 读取逐会议索引状态（meetingId → 记录）。
  Future<Map<String, KbMeetingIndexRecord>> loadMeetingIndex() async {
    final List<QueryRow> rows = await db.customSelect(
      'SELECT meeting_id, content_hash, semantic_model, chunk_count, updated_at '
      'FROM kb_meeting_index',
    ).get();
    final Map<String, KbMeetingIndexRecord> out = <String, KbMeetingIndexRecord>{};
    for (final QueryRow row in rows) {
      final KbMeetingIndexRecord record = KbMeetingIndexRecord(
        meetingId: row.read<String>('meeting_id'),
        contentHash: row.read<String>('content_hash'),
        semanticModel: row.read<String?>('semantic_model'),
        chunkCount: row.read<int>('chunk_count'),
        updatedAt: row.read<String>('updated_at'),
      );
      out[record.meetingId] = record;
    }
    return out;
  }

  /// 读取全部向量（JOIN 分块信息；维度与 BLOB 长度不符的脏数据跳过）。
  Future<List<KbVectorRecord>> loadAllVectors() async {
    final List<QueryRow> rows = await db.customSelect(
      'SELECT c.id AS chunk_id, c.meeting_id, c.source, c.chunk_index, '
      'c.start_ms, c.end_ms, c.speaker, c.text, v.model, v.dim, v.vector '
      'FROM kb_vectors v JOIN kb_chunks c ON c.id = v.chunk_id',
    ).get();
    final List<KbVectorRecord> out = <KbVectorRecord>[];
    for (final QueryRow row in rows) {
      final Uint8List blob = row.read<Uint8List>('vector');
      final int dim = row.read<int>('dim');
      if (dim <= 0 || blob.length != dim * 4) continue;
      out.add(
        KbVectorRecord(
          chunk: KbChunkRecord(
            id: row.read<String>('chunk_id'),
            meetingId: row.read<String>('meeting_id'),
            source: row.read<String>('source'),
            chunkIndex: row.read<int>('chunk_index'),
            startMs: row.read<int>('start_ms'),
            endMs: row.read<int>('end_ms'),
            speaker: row.read<String?>('speaker'),
            text: row.read<String>('text'),
          ),
          model: row.read<String>('model'),
          vector: decodeVector(blob),
        ),
      );
    }
    return out;
  }

  /// 原子替换一场会议的块、向量与索引状态（一次事务）。
  Future<void> replaceMeetingIndex({
    required String meetingId,
    required String contentHash,
    required List<KbChunkDraft> chunks,
    required List<KbVectorWrite> vectors,
    required String updatedAt,
    String? semanticModel,
  }) async {
    await db.transaction(() async {
      await db.customStatement(
        'DELETE FROM kb_vectors WHERE chunk_id IN '
        '(SELECT id FROM kb_chunks WHERE meeting_id = ?)',
        <Object?>[meetingId],
      );
      await db.customStatement(
        'DELETE FROM kb_chunks WHERE meeting_id = ?',
        <Object?>[meetingId],
      );
      for (final KbChunkDraft chunk in chunks) {
        await db.customStatement(
          'INSERT INTO kb_chunks (id, meeting_id, source, chunk_index, start_ms, '
          'end_ms, speaker, text, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
          <Object?>[
            chunk.id,
            chunk.meetingId,
            chunk.source,
            chunk.chunkIndex,
            chunk.startMs,
            chunk.endMs,
            chunk.speaker,
            chunk.text,
            updatedAt,
          ],
        );
      }
      for (final KbVectorWrite vector in vectors) {
        await db.customStatement(
          'INSERT OR REPLACE INTO kb_vectors (chunk_id, model, dim, vector, updated_at) '
          'VALUES (?, ?, ?, ?, ?)',
          <Object?>[
            vector.chunkId,
            vector.model,
            vector.vector.length,
            encodeVector(normalizeVector(vector.vector)),
            updatedAt,
          ],
        );
      }
      await db.customStatement(
        'INSERT OR REPLACE INTO kb_meeting_index '
        '(meeting_id, content_hash, semantic_model, chunk_count, updated_at) '
        'VALUES (?, ?, ?, ?, ?)',
        <Object?>[meetingId, contentHash, semanticModel, chunks.length, updatedAt],
      );
    });
  }

  /// 删除一场会议的全部知识库数据（块 / 向量 / 索引状态）。
  Future<void> dropMeeting(String meetingId) async {
    await db.transaction(() async {
      await db.customStatement(
        'DELETE FROM kb_vectors WHERE chunk_id IN '
        '(SELECT id FROM kb_chunks WHERE meeting_id = ?)',
        <Object?>[meetingId],
      );
      await db.customStatement(
        'DELETE FROM kb_chunks WHERE meeting_id = ?',
        <Object?>[meetingId],
      );
      await db.customStatement(
        'DELETE FROM kb_meeting_index WHERE meeting_id = ?',
        <Object?>[meetingId],
      );
    });
  }

  /// 读取索引统计。
  Future<KbIndexStats> loadStats({
    required int meetingCount,
    String? semanticModel,
  }) async {
    final QueryRow row = (await db.customSelect(
      'SELECT '
      '(SELECT COUNT(*) FROM kb_meeting_index) AS indexed_meetings, '
      '(SELECT COUNT(*) FROM kb_meeting_index WHERE semantic_model IS NOT NULL '
      '  AND semantic_model = ?) AS semantic_meetings, '
      '(SELECT COUNT(*) FROM kb_chunks) AS chunk_count, '
      '(SELECT COUNT(*) FROM kb_vectors) AS vector_count',
      variables: <Variable<Object>>[
        if (semanticModel == null)
          const Variable<String>(null)
        else
          Variable<String>(semanticModel),
      ],
    ).get())
        .first;
    return KbIndexStats(
      meetingCount: meetingCount,
      indexedMeetings: row.read<int>('indexed_meetings'),
      semanticMeetings: row.read<int>('semantic_meetings'),
      chunkCount: row.read<int>('chunk_count'),
      vectorCount: row.read<int>('vector_count'),
      semanticModel: semanticModel,
    );
  }
}
