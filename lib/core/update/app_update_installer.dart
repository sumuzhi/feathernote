/// App 内下载并安装更新。
///
/// 替代原来「跳浏览器手动下载」的体验：点击「立即更新」后，App 内用 Dio 下载 APK
/// （带进度 / 可取消），下载完成后通过原生通道 [MethodChannel] 调起 Android 包安装器。
///
/// 失败兜底：原生通道不可用 / 安装权限被拒 / 下载异常时，回退为打开下载链接由浏览器接管，
/// 保证「更新」入口永远能把用户带向新版，绝不卡死。
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../log/log.dart';
import 'app_update.dart';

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
/// 保证更新入口永远可用。
Future<void> downloadAndInstallUpdate(BuildContext context, RemoteVersion remote) async {
  if (!context.mounted) return;

  final Dio dio = Dio();
  final ValueNotifier<double?> progress = ValueNotifier<double?>(0);
  final CancelToken cancelToken = CancelToken();
  bool cancelled = false;
  BuildContext? dialogCtx;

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
    await _installApk(context, apkFile.path, remote);
    return;
  }

  // 缓存未命中 / 残缺 / 旧版本包：清掉后重新下载。
  if (apkFile.existsSync()) apkFile.deleteSync();
  if (metaFile.existsSync()) metaFile.deleteSync();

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
    if (!CancelToken.isCancel(e)) _fallbackToBrowser(context, remote);
    return;
  } catch (_) {
    _fallbackToBrowser(context, remote);
    return;
  }

  // 文件校验：存在且尺寸合理（< 1MB 视为下载残缺）。
  if (!apkFile.existsSync() || apkFile.lengthSync() < _kMinApkBytes) {
    _fallbackToBrowser(context, remote);
    return;
  }

  // 写入缓存元数据：下次进入直接复用本次已下载的包。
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

  await _installApk(context, apkFile.path, remote);
}

/// 通过原生通道调起 Android 包安装器。
///
/// 前置：检查 [canInstallPackages]；无权限则跳转系统设置页引导用户开启，返回后由用户
/// 再次点击更新。安装通道异常时回退浏览器下载。
Future<void> _installApk(BuildContext context, String apkPath, RemoteVersion remote) async {
  final MethodChannel channel = MethodChannel(_kApkInstallerChannel);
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
    _fallbackToBrowser(context, remote);
  }
}

/// 无法在 App 内完成时，回退为打开下载链接由浏览器接管。
Future<void> _fallbackToBrowser(BuildContext context, RemoteVersion remote) async {
  if (!context.mounted) return;
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('已改用浏览器下载更新'),
      duration: Duration(seconds: 3),
    ));
  }
  final Uri uri = Uri.parse(remote.downloadUrl);
  if (await canLaunchUrl(uri)) {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}

/// 下载进度弹窗（LinearProgressIndicator + 百分比 + 取消）。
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
