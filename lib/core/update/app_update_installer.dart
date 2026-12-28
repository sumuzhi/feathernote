/// App 内下载并安装更新。
///
/// 点击「立即更新」后走**后台下载**：
/// - Android 侧由原生前台服务 `UpdateDownloadService`（dataSync）执行下载，
///   切后台 / 锁屏不中断（前台服务 + PartialWakeLock），通知栏实时展示进度，
///   完成后点击通知可直接调起系统安装器；
/// - 前端进度弹窗提供「后台下载」（关闭弹窗但下载继续）与「取消」；
/// - 下载完成的包写入 files/updates/ 缓存元数据，再次进入直接复用（不重复下载）；
/// - 原生通道不可用（非 Android / 通道异常）时回退到 Dio 前台下载（带进度 / 可取消）；
/// - 任何失败兜底：回退为打开下载链接由浏览器接管，保证更新入口永远能把用户带向新版。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../platform/record_trigger_channel.dart';
import '../log/log.dart';
import 'app_update.dart';
import 'update_downloader.dart';

/// 原生 APK 安装通道名（与 android 侧 [ApkInstallerPlugin] 保持一致）。
const String _kApkInstallerChannel = 'com.feathernote.app/apk_installer';

/// 本地落盘的更新包文件名（位于应用私有 files/updates/，FileProvider 授权范围内）。
const String _kUpdateApkName = 'feathernote-update.apk';

/// 缓存最小合理体积（低于此值视为下载残缺，不可复用）。
const int _kMinApkBytes = 1024 * 1024;

/// 判断本地已缓存的 APK 是否可直接复用（对应同一远端版本、文件完整）。
///
/// 判定：元数据 versionCode / downloadUrl 与当前远端一致，且文件大小与
/// 下载完成时写入的 size 一致并大于 1MB（残缺包不复用）。
bool isCachedUpdateApkValid({
  required File apkFile,
  required File metaFile,
  required RemoteVersion remote,
}) {
  try {
    if (!apkFile.existsSync() || !metaFile.existsSync()) return false;
    final int size = apkFile.lengthSync();
    if (size < _kMinApkBytes) return false;
    final dynamic decoded = jsonDecode(metaFile.readAsStringSync());
    if (decoded is! Map<String, dynamic>) return false;
    return decoded['versionCode'] == remote.versionCode &&
        decoded['downloadUrl'] == remote.downloadUrl &&
        decoded['size'] == size;
  } catch (_) {
    return false;
  }
}

/// 在 App 内下载 [remote] 指向的 APK 并调起安装。
///
/// 该函数**不向上抛异常**：所有错误路径都以回退（浏览器下载）或提示呈现，
/// 保证更新入口永远可用。[client] 仅供测试注入。
Future<void> downloadAndInstallUpdate(
  BuildContext context,
  RemoteVersion remote, {
  UpdateDownloadClient? client,
}) async {
  if (!context.mounted) return;

  // 落盘路径：应用私有 files/updates/（FileProvider 授权范围，无需存储权限）。
  final Directory supportDir = await getApplicationSupportDirectory();
  final Directory updatesDir = Directory(p.join(supportDir.path, 'updates'));
  if (!updatesDir.existsSync()) updatesDir.createSync(recursive: true);
  final File apkFile = File(p.join(updatesDir.path, _kUpdateApkName));
  final File metaFile = File('${apkFile.path}.json');

  // 命中上一次已下载完成的缓存（同一远端版本且文件完整）→ 直接安装，
  // 不再重复下载。
  if (isCachedUpdateApkValid(apkFile: apkFile, metaFile: metaFile, remote: remote)) {
    logInfo('update', '命中已下载的更新包缓存，跳过重复下载', <String, Object?>{
      'version': remote.version,
      'versionCode': remote.versionCode,
      'bytes': apkFile.lengthSync(),
    });
    if (context.mounted) await _installApk(context, apkFile.path, remote);
    return;
  }

  final UpdateDownloadClient downloader = client ?? UpdateDownloadClient.instance;

  // 原生侧已在后台下载同一版本（用户此前点过「后台下载」又回来点立即更新）
  // → 不重开任务，直接附着进度弹窗。
  final UpdateDownloadStatus existing = await downloader.status();
  final bool sameTask = existing.isDownloading &&
      existing.url == remote.downloadUrl &&
      existing.versionCode == remote.versionCode;

  if (!sameTask) {
    // 缓存未命中 / 残缺 / 旧版本包：清掉后重新下载。
    if (apkFile.existsSync()) apkFile.deleteSync();
    if (metaFile.existsSync()) metaFile.deleteSync();

    // 后台下载依赖通知展示进度与「点击安装」：未授权时尝试申请一次（仅前台可见时）。
    await _ensureNotificationPermission();

    final bool started = await downloader.start(
      url: remote.downloadUrl,
      versionCode: remote.versionCode,
      versionName: remote.version,
      apkPath: apkFile.path,
      metaPath: metaFile.path,
    );
    if (!started) {
      // 原生后台下载通道不可用：回退 Dio 前台下载（保持旧行为）。
      if (context.mounted) {
        await _downloadWithDio(context, remote, apkFile, metaFile);
      }
      return;
    }
  }

  if (context.mounted) {
    await _watchBackgroundDownload(context, remote, apkFile, metaFile, downloader);
  }
}

/// 应用在后台下载时尝试申请通知权限（Android 13+）。
///
/// 仅在主界面可见且亮屏未锁屏时弹系统权限页；已授权 / 无法弹窗 / 失败一律忽略，
/// 不阻断下载（无通知权限时前台服务仍可运行，只是通知栏不展示）。
Future<void> _ensureNotificationPermission() async {
  try {
    if (await RecordTriggerChannel.instance.hasNotificationPermission()) return;
    if (!await RecordTriggerChannel.instance.canPromptUi()) return;
    await FlutterForegroundTask.requestNotificationPermission();
  } catch (error) {
    logDebug('update', '通知权限申请失败（忽略，不影响后台下载）：$error');
  }
}

/// 附着后台下载进度弹窗，直到下载结束（或用户选择「后台下载」/「取消」）。
Future<void> _watchBackgroundDownload(
  BuildContext context,
  RemoteVersion remote,
  File apkFile,
  File metaFile,
  UpdateDownloadClient client,
) async {
  final ValueNotifier<UpdateDownloadStatus> state =
      ValueNotifier<UpdateDownloadStatus>(
    const UpdateDownloadStatus(status: UpdateDownloadStatusKind.downloading),
  );
  bool cancelled = false;
  bool finished = false;
  BuildContext? dialogCtx;

  void closeDialog() {
    if (dialogCtx != null && dialogCtx!.mounted) Navigator.of(dialogCtx!).pop();
  }

  Future<void> poll() async {
    if (finished) return;
    final UpdateDownloadStatus s = await client.status();
    state.value = s;
    if (finished) return;
    if (s.isCompleted || s.isFailed || s.isCancelled || s.status == UpdateDownloadStatusKind.idle) {
      finished = true;
      closeDialog();
    }
  }

  final Timer timer = Timer.periodic(const Duration(milliseconds: 300), (_) {
    poll();
  });

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (BuildContext ctx) {
      dialogCtx = ctx;
      return _BackgroundDownloadDialog(
        state: state,
        onBackground: () {
          finished = true;
          closeDialog();
        },
        onCancel: () async {
          cancelled = true;
          finished = true;
          await client.cancel();
          closeDialog();
        },
      );
    },
  );
  timer.cancel();
  if (cancelled) return;

  // 以最新状态收尾：完成 → 安装；仍在下载 → 已转入后台；失败 → 浏览器兜底。
  final UpdateDownloadStatus finalState = await client.status();
  if (finalState.isDownloading) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('已转入后台下载，完成后会通知你'),
        duration: Duration(seconds: 3),
      ));
    }
    return;
  }
  if (finalState.isCompleted) {
    await _ensureCachedMeta(apkFile, metaFile, remote);
    if (!isCachedUpdateApkValid(apkFile: apkFile, metaFile: metaFile, remote: remote)) {
      if (context.mounted) await _fallbackToBrowser(context, remote);
      return;
    }
    logInfo('update', '后台下载完成，调起安装', <String, Object?>{
      'version': remote.version,
      'versionCode': remote.versionCode,
      'bytes': apkFile.lengthSync(),
    });
    if (context.mounted) await _installApk(context, apkFile.path, remote);
    return;
  }
  if (finalState.isFailed) {
    if (context.mounted) {
      await _fallbackToBrowser(
        context,
        remote,
        message: '下载失败，已改用浏览器下载更新',
      );
    }
  }
  // cancelled / idle：用户取消或任务已不在，直接返回。
}

/// 回退：Dio 前台下载（带进度弹窗 / 可取消），用于原生后台通道不可用的环境。
Future<void> _downloadWithDio(
  BuildContext context,
  RemoteVersion remote,
  File apkFile,
  File metaFile,
) async {
  if (!context.mounted) return;
  final Dio dio = Dio();
  final ValueNotifier<double?> progress = ValueNotifier<double?>(0);
  final CancelToken cancelToken = CancelToken();
  bool cancelled = false;
  BuildContext? dialogCtx;

  // 启动下载（不 await —— 进度驱动进度弹窗）。
  final Future<void> downloadFuture = dio
      .download(
        remote.downloadUrl,
        apkFile.path,
        cancelToken: cancelToken,
        options: Options(
          sendTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(minutes: 5),
        ),
        onReceiveProgress: (int received, int total) {
          progress.value = total > 0 ? received / total : null;
        },
      )
      .then((_) {
        progress.value = 1;
        if (dialogCtx != null && dialogCtx!.mounted) Navigator.of(dialogCtx!).pop(true);
      });

  await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (BuildContext ctx) {
      dialogCtx = ctx;
      return _DownloadDialog(
        progress: progress,
        onCancel: () {
          cancelled = true;
          cancelToken.cancel('user-cancel');
          if (dialogCtx != null && dialogCtx!.mounted) Navigator.of(dialogCtx!).pop(false);
        },
      );
    },
  );
  if (cancelled) return;

  // 等待下载真正结束：成功已在 then 里 pop；取消 / 错误在此统一回退。
  try {
    await downloadFuture;
  } on DioException catch (e) {
    if (!CancelToken.isCancel(e) && context.mounted) {
      await _fallbackToBrowser(context, remote);
    }
    return;
  } catch (_) {
    if (context.mounted) await _fallbackToBrowser(context, remote);
    return;
  }

  // 文件校验：存在且尺寸合理（< 1MB 视为下载残缺）。
  if (!apkFile.existsSync() || apkFile.lengthSync() < _kMinApkBytes) {
    if (context.mounted) await _fallbackToBrowser(context, remote);
    return;
  }

  await _ensureCachedMeta(apkFile, metaFile, remote);
  if (context.mounted) await _installApk(context, apkFile.path, remote);
}

/// 写入（或补写）缓存元数据：下次进入直接复用本次已下载的包。
Future<void> _ensureCachedMeta(
  File apkFile,
  File metaFile,
  RemoteVersion remote,
) async {
  if (isCachedUpdateApkValid(apkFile: apkFile, metaFile: metaFile, remote: remote)) {
    return;
  }
  if (!apkFile.existsSync()) return;
  try {
    await metaFile.writeAsString(
      jsonEncode(<String, dynamic>{
        'versionCode': remote.versionCode,
        'downloadUrl': remote.downloadUrl,
        'size': apkFile.lengthSync(),
      }),
      flush: true,
    );
  } catch (error) {
    logWarn('update', '写入更新包缓存元数据失败（仅影响下次复用）：$error');
  }
}

/// 通过原生通道调起 Android 包安装器。
///
/// 前置：检查 [canInstallPackages]；无权限则跳转系统设置页引导用户开启，返回后由用户
/// 再次点击更新。安装通道异常时回退浏览器下载。
Future<void> _installApk(BuildContext context, String apkPath, RemoteVersion remote) async {
  const MethodChannel channel = MethodChannel(_kApkInstallerChannel);
  try {
    final bool canInstall = await channel.invokeMethod<bool>('canInstallPackages') ?? false;
    if (!canInstall) {
      await channel.invokeMethod<void>('requestInstallPermission');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('请允许安装未知应用后重试'),
          duration: Duration(seconds: 3),
        ));
      }
      return;
    }
    await channel.invokeMethod<void>('installApk', <String, String>{'path': apkPath});
  } on PlatformException {
    if (context.mounted) await _fallbackToBrowser(context, remote);
  } on MissingPluginException {
    if (context.mounted) await _fallbackToBrowser(context, remote);
  }
}

/// 无法在 App 内完成时，回退为打开下载链接由浏览器接管。
Future<void> _fallbackToBrowser(
  BuildContext context,
  RemoteVersion remote, {
  String message = '已改用浏览器下载更新',
}) async {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(message),
    duration: const Duration(seconds: 3),
  ));
  final Uri uri = Uri.parse(remote.downloadUrl);
  if (await canLaunchUrl(uri)) {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}

/// 后台下载进度弹窗：进度条 + 百分比/大小 + 「取消」与「后台下载」。
class _BackgroundDownloadDialog extends StatelessWidget {
  /// 构造后台下载进度弹窗。
  const _BackgroundDownloadDialog({
    required this.state,
    required this.onBackground,
    required this.onCancel,
  });

  /// 原生下载状态（轮询刷新）。
  final ValueNotifier<UpdateDownloadStatus> state;

  /// 关闭弹窗但继续后台下载。
  final VoidCallback onBackground;

  /// 取消下载并清理。
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final TextStyle? hintStyle = Theme.of(context).textTheme.bodySmall;
    return AlertDialog(
      title: const Text('正在下载更新'),
      content: ValueListenableBuilder<UpdateDownloadStatus>(
        valueListenable: state,
        builder: (BuildContext ctx, UpdateDownloadStatus s, _) {
          final double? progress = s.progress;
          final String detail;
          if (progress != null) {
            detail = '${(progress * 100).toStringAsFixed(0)}%'
                '（${_formatBytes(s.received)} / ${_formatBytes(s.total)}）';
          } else if (s.received > 0) {
            detail = '已下载 ${_formatBytes(s.received)}';
          } else {
            detail = '准备中…';
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (progress == null)
                const LinearProgressIndicator()
              else
                LinearProgressIndicator(value: progress),
              const SizedBox(height: 8),
              Text(detail),
              const SizedBox(height: 12),
              Text(
                '可切换到后台或锁屏，下载会继续进行',
                style: hintStyle,
                textAlign: TextAlign.center,
              ),
            ],
          );
        },
      ),
      actions: <Widget>[
        TextButton(onPressed: onCancel, child: const Text('取消')),
        FilledButton(onPressed: onBackground, child: const Text('后台下载')),
      ],
    );
  }

  static String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// 下载进度弹窗（LinearProgressIndicator + 百分比 + 取消，Dio 前台回退用）。
class _DownloadDialog extends StatelessWidget {
  /// 构造下载进度弹窗。
  const _DownloadDialog({required this.progress, required this.onCancel});

  /// 进度（null = 不确定 / 准备中）。
  final ValueNotifier<double?> progress;

  /// 取消回调。
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('正在下载更新'),
      content: ValueListenableBuilder<double?>(
        valueListenable: progress,
        builder: (BuildContext ctx, double? value, _) => Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (value == null)
              const LinearProgressIndicator()
            else
              LinearProgressIndicator(value: value),
            const SizedBox(height: 8),
            Text(value == null ? '准备中…' : '${(value * 100).toStringAsFixed(0)}%'),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(onPressed: onCancel, child: const Text('取消')),
      ],
    );
  }
}
