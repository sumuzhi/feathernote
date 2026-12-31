/// schema v4 → v5 迁移：存量库升级后建出知识库三表，外键级联清理生效。
library;

import 'dart:io';

import 'package:drift/drift.dart' show QueryRow;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/backend/kb/kb_store.dart';
import 'package:smart_minutes_flutter/backend/storage/app_database.dart';
import 'package:smart_minutes_flutter/backend/storage/meeting_repository.dart';
import 'package:smart_minutes_flutter/backend/storage/schema.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('v4 存量库升级到 v5：创建知识库三表且删会议会级联清块', () async {
    final Directory tmpDir = Directory.systemTemp.createTempSync('sm_kb_v5');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final String dbPath = '${tmpDir.path}/minutes_v4.db';

    // 用 v4 的 DDL（不含 kb_* 表）搭一个真实存量库。
    final Database raw = sqlite3.open(dbPath);
    try {
      raw.execute('PRAGMA foreign_keys = ON');
      for (final String statement in kSchemaStatements) {
        if (statement.contains('kb_')) continue;
        raw.execute(statement);
      }
      raw.execute(
        "INSERT INTO schema_meta(key, value) VALUES('$kSchemaMetaVersionKey', '4')",
      );
      raw.execute(
        "INSERT INTO meetings (id, title, created_at) VALUES ('m-old', '老会议', '2026-10-01T00:00:00.000Z')",
      );
      raw.execute('PRAGMA user_version = 4');
    } finally {
      raw.close();
    }

    final AppDatabase db = AppDatabase.forTesting(NativeDatabase(File(dbPath)));
    addTearDown(db.close);
    final DriftMeetingRepository repo = DriftMeetingRepository(db);

    expect(await repo.schemaVersion(), 5);

    // 三张知识库表已建出。
    final List<QueryRow> tables = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'kb_%' ORDER BY name",
        )
        .get();
    expect(
      tables.map((QueryRow r) => r.read<String>('name')).toList(),
      <String>['kb_chunks', 'kb_meeting_index', 'kb_vectors'],
    );

    // 旧数据保活，且可写入知识库块。
    expect((await repo.listMeetings()).single.title, '老会议');
    await db.customStatement(
      'INSERT INTO kb_chunks (id, meeting_id, source, chunk_index, start_ms, end_ms, speaker, text, created_at) '
      "VALUES ('m-old#m0', 'm-old', 'minutes', 0, 0, 0, NULL, '旧纪要内容', '2026-10-01T00:00:00.000Z')",
    );
    await db.customStatement(
      'INSERT INTO kb_vectors (chunk_id, model, dim, vector, updated_at) '
      "VALUES ('m-old#m0', 'local-hash-v1', 1, X'0000803F', '2026-10-01T00:00:00.000Z')",
    );
    final KbStore store = KbStore(db);
    expect((await store.loadAllVectors()).single.chunk.text, '旧纪要内容');

    // 外键级联：删除会议 → kb_chunks / kb_vectors 一并清空。
    await repo.deleteMeeting('m-old');
    expect(await store.loadAllVectors(), isEmpty);
    final QueryRow chunksLeft = await db
        .customSelect('SELECT COUNT(*) AS c FROM kb_chunks')
        .getSingle();
    expect(chunksLeft.read<int>('c'), 0);
  });
}
