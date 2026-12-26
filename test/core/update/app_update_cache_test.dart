/// 更新包缓存复用判定单测（第二次进入不重复下载）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/core/update/app_update.dart';
import 'package:smart_minutes_flutter/core/update/app_update_installer.dart';

void main() {
  late Directory tmp;
  late File apk;
  late File meta;
  const RemoteVersion remote = RemoteVersion(
    version: '1.0.28',
    versionCode: 2029,
    downloadUrl: 'https://x/a.apk',
  );

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('sm_update_cache_test');
    apk = File('${tmp.path}/update.apk');
    meta = File('${apk.path}.json');
    apk.writeAsBytesSync(List<int>.filled(1024 * 1024 + 10, 0));
    meta.writeAsStringSync(jsonEncode(<String, dynamic>{
      'versionCode': 2029,
      'downloadUrl': 'https://x/a.apk',
      'size': apk.lengthSync(),
    }));
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  test('同版本同链接且大小一致 → 命中缓存', () {
    expect(isCachedUpdateApkValid(apkFile: apk, metaFile: meta, remote: remote), isTrue);
  });

  test('远端版本变化 → 不复用旧包', () {
    const RemoteVersion newer = RemoteVersion(
      version: '1.0.29',
      versionCode: 2030,
      downloadUrl: 'https://x/a.apk',
    );
    expect(isCachedUpdateApkValid(apkFile: apk, metaFile: meta, remote: newer), isFalse);
  });

  test('下载地址变化 / 文件残缺 / 缺元数据 → 不复用', () {
    const RemoteVersion otherUrl = RemoteVersion(
      version: '1.0.28',
      versionCode: 2029,
      downloadUrl: 'https://x/b.apk',
    );
    expect(isCachedUpdateApkValid(apkFile: apk, metaFile: meta, remote: otherUrl), isFalse);
    apk.writeAsBytesSync(<int>[1, 2, 3]);
    expect(isCachedUpdateApkValid(apkFile: apk, metaFile: meta, remote: remote), isFalse);
    apk.writeAsBytesSync(List<int>.filled(1024 * 1024 + 10, 0));
    meta.writeAsStringSync('not-json');
    expect(isCachedUpdateApkValid(apkFile: apk, metaFile: meta, remote: remote), isFalse);
  });
}
