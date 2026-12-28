package com.smartminutes.smart_minutes_flutter

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * App 更新包后台下载通道（`com.feathernote.app/update_download`）。
 *
 * 桥接 Dart 侧 [UpdateDownloadClient] 与原生前台下载服务 [UpdateDownloadService]：
 * - `start`：启动前台服务下载（带进度通知 / 断点续传 / 完成通知可直接安装）；
 * - `status`：拉取当前下载状态快照（Dart 侧进度弹窗轮询用）；
 * - `cancel`：取消当前下载并清理分片文件。
 *
 * 通道不依赖 Activity（由 [FeatherNoteApplication.ensureEngine] 在进程级引擎上注册），
 * 因此 App 在后台 / 息屏时服务仍在同进程内持续通过 `status` 提供状态。
 */
object UpdateDownloadChannel {
    private const val CHANNEL = "com.feathernote.app/update_download"

    fun register(engine: FlutterEngine, context: Context) {
        val appContext = context.applicationContext
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        val url = call.argument<String>("url")
                        val versionCode = (call.argument<Number>("versionCode") ?: 0).toInt()
                        val versionName = call.argument<String>("versionName") ?: ""
                        val apkPath = call.argument<String>("apkPath")
                        val metaPath = call.argument<String>("metaPath")
                        if (url.isNullOrEmpty() || apkPath.isNullOrEmpty() || metaPath.isNullOrEmpty()) {
                            result.error("BAD_ARGS", "url / apkPath / metaPath 不能为空", null)
                        } else {
                            try {
                                UpdateDownloadService.start(
                                    appContext, url, versionCode, versionName, apkPath, metaPath,
                                )
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("START_FAILED", e.message, null)
                            }
                        }
                    }
                    "status" -> result.success(UpdateDownloadService.snapshot())
                    "cancel" -> {
                        try {
                            UpdateDownloadService.cancel()
                        } catch (_: Throwable) {
                        }
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
