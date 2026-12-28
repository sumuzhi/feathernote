/// App 内更新「后台下载」流程单测（widget 级，注入假原生下载客户端）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/core/update/app_update.dart';
import 'package:smart_minutes_flutter/core/update/app_update_installer.dart';
import 'package:smart_minutes_flutter/core/update/update_downloader.dart';

/// 可控的原生下载客户端替身。
class _FakeUpdateDownloadClient extends UpdateDownloadClient {
  _FakeUpdateDownloadClient({required this.state, this.stateAfterStart});

  UpdateDownloadStatus state;

  /// start 调用后切换到的状态（模拟原生下载开始 / 推进）。
  UpdateDownloadStatus? stateAfterStart;
  bool started = false;
  bool cancelled = false;
  String? startedUrl;
  int? startedVersionCode;
  String? startedApkPath;
  String? startedMetaPath;

  /// 模拟原生落盘（下载完成后 APK 与缓存元数据就位）。
  void writeCompletedFiles() {
    final File apk = File(startedApkPath!);
    apk.parent.createSync(recursive: true);
    apk.writeAsBytesSync(List<int>.filled(1024 * 1024 + 8, 0));
    File(startedMetaPath!).writeAsStringSync(jsonEncode(<String, dynamic>{
      'versionCode': startedVersionCode,
      'downloadUrl': startedUrl,
      'size': apk.lengthSync(),
    }));
    state = UpdateDownloadStatus(
      status: UpdateDownloadStatusKind.completed,
      received: apk.lengthSync(),
      total: apk.lengthSync(),
      url: startedUrl,
      versionCode: startedVersionCode ?? 0,
    );
  }

  @override
  Future<bool> start({
    required String url,
    required int versionCode,
    required String versionName,
    required String apkPath,
    required String metaPath,
  }) async {
    started = true;
    startedUrl = url;
    startedVersionCode = versionCode;
    startedApkPath = apkPath;
    startedMetaPath = metaPath;
    if (stateAfterStart != null) state = stateAfterStart!;
    return true;
  }

  @override
  Future<UpdateDownloadStatus> status() async => state;

  @override
  Future<void> cancel() async {
    cancelled = true;
    state = const UpdateDownloadStatus(status: UpdateDownloadStatusKind.cancelled);
  }
}

void main() {
  const MethodChannel pathProviderChannel =
      MethodChannel('plugins.flutter.io/path_provider');
  const MethodChannel triggerChannel =
      MethodChannel('feathernote/record_trigger');
  const MethodChannel installerChannel =
      MethodChannel('com.feathernote.app/apk_installer');

  const RemoteVersion remote = RemoteVersion(
    version: '1.0.39',
    versionCode: 2040,
    downloadUrl: 'https://example.com/feathernote-release.apk',
  );

  late Directory tmpDir;
  final List<String> installedPaths = <String>[];

  setUp(() {
    tmpDir = Directory.systemTemp.createTempSync('sm_update_bg_test');
    installedPaths.clear();
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    messenger.setMockMethodCallHandler(pathProviderChannel, (MethodCall call) async {
      if (call.method == 'getApplicationSupportDirectory') return tmpDir.path;
      return null;
    });
    messenger.setMockMethodCallHandler(triggerChannel, (MethodCall call) async {
      if (call.method == 'hasNotificationPermission') return true;
      if (call.method == 'canPromptUi') return true;
      return null;
    });
    messenger.setMockMethodCallHandler(installerChannel, (MethodCall call) async {
      switch (call.method) {
        case 'canInstallPackages':
          return true;
        case 'installApk':
          final Map<Object?, Object?>? args =
              call.arguments as Map<Object?, Object?>?;
          final String? path = args?['path'] as String?;
          if (path != null) installedPaths.add(path);
          return null;
        default:
          return null;
      }
    });
  });

  tearDown(() {
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(pathProviderChannel, null);
    messenger.setMockMethodCallHandler(triggerChannel, null);
    messenger.setMockMethodCallHandler(installerChannel, null);
    if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
  });

  Widget buildHost(_FakeUpdateDownloadClient client) {
    return MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () =>
                downloadAndInstallUpdate(context, remote, client: client),
            child: const Text('更新'),
          ),
        ),
      ),
    );
  }

  testWidgets('下载中弹进度弹窗，点「后台下载」关闭弹窗并提示继续后台下载', (WidgetTester tester) async {
    final _FakeUpdateDownloadClient client = _FakeUpdateDownloadClient(
      state: const UpdateDownloadStatus(status: UpdateDownloadStatusKind.idle),
      stateAfterStart: const UpdateDownloadStatus(
        status: UpdateDownloadStatusKind.downloading,
        received: 50,
        total: 200,
        url: 'https://example.com/feathernote-release.apk',
        versionCode: 2040,
      ),
    );
    await tester.pumpWidget(buildHost(client));

    await tester.tap(find.text('更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(client.started, isTrue);
    expect(find.text('正在下载更新'), findsOneWidget);
    // 等第一次轮询（300ms）刷新到原生实际进度。
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(find.textContaining('25%'), findsOneWidget);
    expect(find.text('可切换到后台或锁屏，下载会继续进行'), findsOneWidget);
    expect(find.text('后台下载'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);

    await tester.tap(find.text('后台下载'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('正在下载更新'), findsNothing);
    expect(find.text('已转入后台下载，完成后会通知你'), findsOneWidget);
    expect(client.cancelled, isFalse);
  });

  testWidgets('下载完成自动关闭弹窗并调起安装', (WidgetTester tester) async {
    final _AutoCompleteClient fake = _AutoCompleteClient();
    await tester.pumpWidget(buildHost(fake));

    await tester.tap(find.text('更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(fake.started, isTrue);
    // 等一次进度轮询（300ms）触发完成收尾 + 安装器调用。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('正在下载更新'), findsNothing);
    expect(installedPaths, hasLength(1));
    expect(installedPaths.first, endsWith('feathernote-update.apk'));
  });

  testWidgets('同版本后台下载已在运行时不重复启动，直接附着进度弹窗', (WidgetTester tester) async {
    final _FakeUpdateDownloadClient client = _FakeUpdateDownloadClient(
      state: const UpdateDownloadStatus(
        status: UpdateDownloadStatusKind.downloading,
        received: 80,
        total: 200,
        url: 'https://example.com/feathernote-release.apk',
        versionCode: 2040,
      ),
    );
    await tester.pumpWidget(buildHost(client));

    await tester.tap(find.text('更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(client.started, isFalse);
    expect(find.text('正在下载更新'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(find.textContaining('40%'), findsOneWidget);

    // 收尾：关闭弹窗（避免周期轮询定时器残留）。
    await tester.tap(find.text('后台下载'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('已转入后台下载，完成后会通知你'), findsOneWidget);
  });

  testWidgets('点「取消」关闭弹窗并通知原生取消', (WidgetTester tester) async {
    final _FakeUpdateDownloadClient client = _FakeUpdateDownloadClient(
      state: const UpdateDownloadStatus(status: UpdateDownloadStatusKind.idle),
      stateAfterStart: const UpdateDownloadStatus(
        status: UpdateDownloadStatusKind.downloading,
        received: 20,
        total: 200,
        url: 'https://example.com/feathernote-release.apk',
        versionCode: 2040,
      ),
    );
    await tester.pumpWidget(buildHost(client));

    await tester.tap(find.text('更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('正在下载更新'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(client.cancelled, isTrue);
    expect(find.text('正在下载更新'), findsNothing);
    expect(installedPaths, isEmpty);
  });
}

/// 在 start 之后把状态切换为「已完成并落盘」的替身（模拟原生后台下载完成）。
class _AutoCompleteClient extends _FakeUpdateDownloadClient {
  _AutoCompleteClient()
      : super(
          state: const UpdateDownloadStatus(status: UpdateDownloadStatusKind.idle),
        );

  bool _written = false;

  @override
  Future<UpdateDownloadStatus> status() async {
    if (!started) {
      return const UpdateDownloadStatus(status: UpdateDownloadStatusKind.idle);
    }
    if (!_written) {
      writeCompletedFiles();
      _written = true;
    }
    return state;
  }
}
