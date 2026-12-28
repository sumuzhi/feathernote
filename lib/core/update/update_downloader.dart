/// App 更新包后台下载（原生前台服务通道，Dart 侧）。
///
/// 与原生 `UpdateDownloadChannel` / `UpdateDownloadService`（`dataSync` 前台服务）对接：
/// - 切后台 / 锁屏后继续下载（前台服务 + PartialWakeLock）；
/// - 通知栏实时展示进度，完成后点击通知直接调起安装；
/// - 原生支持 HTTP Range 断点续传，下载完成后写与 [isCachedUpdateApkValid] 一致的缓存元数据。
///
/// 本文件只做通道封装与状态解析，不依赖 Widget，便于单测。
library;

import 'package:flutter/services.dart';

/// 原生下载状态常量（与 Kotlin 侧 `UpdateDownloadService.STATUS_*` 一致）。
class UpdateDownloadStatusKind {
  UpdateDownloadStatusKind._();

  static const String idle = 'idle';
  static const String downloading = 'downloading';
  static const String completed = 'completed';
  static const String failed = 'failed';
  static const String cancelled = 'cancelled';
}

/// 原生下载服务的状态快照。
class UpdateDownloadStatus {
  const UpdateDownloadStatus({
    required this.status,
    this.received = 0,
    this.total = -1,
    this.error,
    this.url,
    this.versionCode = 0,
  });

  /// 从原生 `status` 返回的 Map 解析（字段缺失 / 类型异常给安全默认值，不抛错）。
  factory UpdateDownloadStatus.fromMap(Map<Object?, Object?>? raw) {
    if (raw == null) {
      return const UpdateDownloadStatus(status: UpdateDownloadStatusKind.idle);
    }
    final int totalValue = _intOr(raw['total'], -1);
    return UpdateDownloadStatus(
      status: raw['status'] as String? ?? UpdateDownloadStatusKind.idle,
      received: _intOr(raw['received'], 0).clamp(0, 1 << 62),
      total: totalValue < 0 ? -1 : totalValue,
      error: raw['error'] as String?,
      url: raw['url'] as String?,
      versionCode: _intOr(raw['versionCode'], 0),
    );
  }

  static int _intOr(Object? value, int fallback) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? fallback;
    return fallback;
  }

  /// 状态：idle / downloading / completed / failed / cancelled。
  final String status;

  /// 已下载字节数。
  final int received;

  /// 总字节数；`-1` 表示服务端未给出（进度不确定）。
  final int total;

  /// 失败原因（仅 failed 时有值）。
  final String? error;

  /// 下载地址。
  final String? url;

  /// 远端 versionCode。
  final int versionCode;

  /// 是否正在下载。
  bool get isDownloading => status == UpdateDownloadStatusKind.downloading;

  /// 是否已下载完成。
  bool get isCompleted => status == UpdateDownloadStatusKind.completed;

  /// 是否失败。
  bool get isFailed => status == UpdateDownloadStatusKind.failed;

  /// 是否已取消。
  bool get isCancelled => status == UpdateDownloadStatusKind.cancelled;

  /// 进度 0..1；总大小未知时返回 null（不确定进度）。
  double? get progress {
    if (total <= 0) return null;
    return (received / total).clamp(0.0, 1.0);
  }

  @override
  String toString() =>
      'UpdateDownloadStatus(status=$status, received=$received, total=$total, '
      'versionCode=$versionCode, error=$error)';
}

/// 后台更新下载原生通道封装（`com.feathernote.app/update_download`）。
class UpdateDownloadClient {
  /// 构造客户端（可注入 [MethodChannel] 便于单测）。
  const UpdateDownloadClient([this._channel = _defaultChannel]);

  /// 全局默认实例。
  static const UpdateDownloadClient instance = UpdateDownloadClient();

  static const MethodChannel _defaultChannel =
      MethodChannel('com.feathernote.app/update_download');

  final MethodChannel _channel;

  /// 启动后台下载。返回 false 表示原生通道不可用 / 启动失败（调用方应回退）。
  Future<bool> start({
    required String url,
    required int versionCode,
    required String versionName,
    required String apkPath,
    required String metaPath,
  }) async {
    try {
      final bool? ok = await _channel.invokeMethod<bool>('start', <String, Object?>{
        'url': url,
        'versionCode': versionCode,
        'versionName': versionName,
        'apkPath': apkPath,
        'metaPath': metaPath,
      });
      return ok ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 查询当前下载状态（通道不可用时按 idle 处理）。
  Future<UpdateDownloadStatus> status() async {
    try {
      final Map<Object?, Object?>? raw =
          await _channel.invokeMethod<Map<Object?, Object?>>('status');
      return UpdateDownloadStatus.fromMap(raw);
    } on PlatformException {
      return const UpdateDownloadStatus(status: UpdateDownloadStatusKind.idle);
    } on MissingPluginException {
      return const UpdateDownloadStatus(status: UpdateDownloadStatusKind.idle);
    }
  }

  /// 取消当前下载（异常吞掉：取消是尽力而为）。
  Future<void> cancel() async {
    try {
      await _channel.invokeMethod<void>('cancel');
    } on PlatformException {
      // 忽略
    } on MissingPluginException {
      // 忽略
    }
  }
}
