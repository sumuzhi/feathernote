/// 后台更新下载状态解析单测。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/core/update/update_downloader.dart';

void main() {
  test('空值 / 缺字段 → 安全默认 idle', () {
    final UpdateDownloadStatus a = UpdateDownloadStatus.fromMap(null);
    expect(a.status, UpdateDownloadStatusKind.idle);
    expect(a.received, 0);
    expect(a.total, -1);
    expect(a.progress, isNull);

    final UpdateDownloadStatus b = UpdateDownloadStatus.fromMap(<Object?, Object?>{});
    expect(b.status, UpdateDownloadStatusKind.idle);
    expect(b.isDownloading, isFalse);
    expect(b.isCompleted, isFalse);
    expect(b.progress, isNull);
  });

  test('下载中：进度按 received/total 计算并限制在 0..1', () {
    final UpdateDownloadStatus s = UpdateDownloadStatus.fromMap(<Object?, Object?>{
      'status': 'downloading',
      'received': 50,
      'total': 200,
      'url': 'https://x/a.apk',
      'versionCode': 2040,
    });
    expect(s.isDownloading, isTrue);
    expect(s.progress, closeTo(0.25, 1e-9));
    expect(s.url, 'https://x/a.apk');
    expect(s.versionCode, 2040);

    final UpdateDownloadStatus over = UpdateDownloadStatus.fromMap(<Object?, Object?>{
      'status': 'downloading',
      'received': 300,
      'total': 200,
    });
    expect(over.progress, 1.0);
  });

  test('总大小未知（total<=0）→ progress 为 null（不确定进度）', () {
    final UpdateDownloadStatus s = UpdateDownloadStatus.fromMap(<Object?, Object?>{
      'status': 'downloading',
      'received': 1024,
      'total': -1,
    });
    expect(s.progress, isNull);
    expect(s.received, 1024);
  });

  test('completed / failed / cancelled 状态判定', () {
    final UpdateDownloadStatus done = UpdateDownloadStatus.fromMap(<Object?, Object?>{
      'status': 'completed',
      'received': 2048,
      'total': 2048,
    });
    expect(done.isCompleted, isTrue);
    expect(done.progress, 1.0);

    final UpdateDownloadStatus failed = UpdateDownloadStatus.fromMap(<Object?, Object?>{
      'status': 'failed',
      'error': '下载中断',
    });
    expect(failed.isFailed, isTrue);
    expect(failed.error, '下载中断');

    final UpdateDownloadStatus cancelled = UpdateDownloadStatus.fromMap(<Object?, Object?>{
      'status': 'cancelled',
    });
    expect(cancelled.isCancelled, isTrue);
  });

  test('数值字段以字符串 / double 形式返回时也能容错解析', () {
    final UpdateDownloadStatus s = UpdateDownloadStatus.fromMap(<Object?, Object?>{
      'status': 'downloading',
      'received': '100',
      'total': 400.0,
      'versionCode': '2040',
    });
    expect(s.received, 100);
    expect(s.total, 400);
    expect(s.versionCode, 2040);
    expect(s.progress, closeTo(0.25, 1e-9));
  });
}
