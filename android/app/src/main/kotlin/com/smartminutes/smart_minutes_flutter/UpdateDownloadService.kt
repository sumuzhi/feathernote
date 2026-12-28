package com.smartminutes.smart_minutes_flutter

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.core.content.FileProvider
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale

/**
 * 更新包后台下载前台服务（`foregroundServiceType="dataSync"`）。
 *
 * ## 为什么是原生前台服务
 * App 内更新包通常 20MB+，Dio 前台下载在用户切后台 / 锁屏 / 系统回收进程后会中断。
 * 这里把下载放到原生前台服务里：
 * - `dataSync` 型前台服务 + `PartialWakeLock`：切后台 / 锁屏后继续下载；
 * - 通知栏实时展示进度（百分比 + 已下载/总大小），点击可回到 App；
 * - 下载完成后发「点击安装」通知（FileProvider content:// URI 直达系统安装器）；
 * - HTTP Range 断点续传：失败 / 取消后重新下载可复用已落盘的 `.part` 分片；
 * - 完成后写与 Dart 侧缓存校验一致的元数据（`<apk>.json`），再次进入直接复用。
 *
 * ## 与 Dart 的协作
 * 通过 [UpdateDownloadChannel] 暴露 `start` / `status` / `cancel`；
 * 状态保存在进程级静态字段，Dart 侧轮询 `status` 驱动进度弹窗。
 * 下载完成 / 失败 / 取消后服务自行 `stopSelf()`，不长期占用前台服务。
 */
class UpdateDownloadService : Service() {

    companion object {
        private const val TAG = "UpdateDownloadService"
        private const val CHANNEL_ID = "feathernote_update_download"
        private const val NOTIFICATION_ID = 258
        private const val FILE_PROVIDER_AUTHORITY = "com.feathernote.app.update.fileprovider"

        private const val ACTION_START = "com.feathernote.app.action.UPDATE_DOWNLOAD_START"

        const val STATUS_IDLE = "idle"
        const val STATUS_DOWNLOADING = "downloading"
        const val STATUS_COMPLETED = "completed"
        const val STATUS_FAILED = "failed"
        const val STATUS_CANCELLED = "cancelled"

        private const val EXTRA_URL = "url"
        private const val EXTRA_VERSION_CODE = "versionCode"
        private const val EXTRA_VERSION_NAME = "versionName"
        private const val EXTRA_APK_PATH = "apkPath"
        private const val EXTRA_META_PATH = "metaPath"

        private const val CONNECT_TIMEOUT_MS = 15_000
        private const val READ_TIMEOUT_MS = 30_000
        private const val WAKE_LOCK_TIMEOUT_MS = 30 * 60 * 1000L

        /** 当前状态（进程级，供 Dart 轮询）。 */
        @Volatile private var status: String = STATUS_IDLE

        /** 已下载字节数。 */
        @Volatile private var received: Long = 0

        /** 总字节数（-1 表示服务端未给出）。 */
        @Volatile private var total: Long = -1

        /** 失败原因（仅 failed 时有值）。 */
        @Volatile private var error: String? = null

        /** 当前（或最近一次）任务的下载地址与版本。 */
        @Volatile private var currentUrl: String? = null
        @Volatile private var currentVersionCode: Int = 0

        /** 取消请求标记（worker 在检查点响应）。 */
        @Volatile private var cancelRequested: Boolean = false

        /** 当前连接（取消时主动 disconnect 以立即打断阻塞读）。 */
        @Volatile private var activeConnection: HttpURLConnection? = null

        /** 任务代次：多次 start 时防止旧 worker 收尾覆盖新任务状态。 */
        private var generation: Int = 0

        /** 状态快照（Dart 侧 `status` 方法返回值）。 */
        fun snapshot(): Map<String, Any?> = mapOf(
            "status" to status,
            "received" to received,
            "total" to total,
            "error" to error,
            "url" to currentUrl,
            "versionCode" to currentVersionCode,
        )

        /** 启动（或复用）后台下载。 */
        fun start(
            context: Context,
            url: String,
            versionCode: Int,
            versionName: String,
            apkPath: String,
            metaPath: String,
        ) {
            val intent = Intent(context, UpdateDownloadService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_URL, url)
                putExtra(EXTRA_VERSION_CODE, versionCode)
                putExtra(EXTRA_VERSION_NAME, versionName)
                putExtra(EXTRA_APK_PATH, apkPath)
                putExtra(EXTRA_META_PATH, metaPath)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        /** 取消下载：置标记并断开连接，由 worker 清理分片并停止服务。 */
        fun cancel() {
            cancelRequested = true
            try {
                activeConnection?.disconnect()
            } catch (_: Throwable) {
            }
        }
    }

    /** 服务当前是否处于前台（用于避免重复 startForeground / 正确移除通知）。 */
    private var isForeground = false

    /** 下载线程与运行标记。 */
    private var worker: Thread? = null
    @Volatile private var workerRunning = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action != ACTION_START) {
            stopSelfResult(startId)
            return START_NOT_STICKY
        }
        val url = intent.getStringExtra(EXTRA_URL)
        val apkPath = intent.getStringExtra(EXTRA_APK_PATH)
        val metaPath = intent.getStringExtra(EXTRA_META_PATH)
        if (url.isNullOrEmpty() || apkPath.isNullOrEmpty() || metaPath.isNullOrEmpty()) {
            stopSelfResult(startId)
            return START_NOT_STICKY
        }
        val versionCode = intent.getIntExtra(EXTRA_VERSION_CODE, 0)
        val versionName = intent.getStringExtra(EXTRA_VERSION_NAME) ?: ""

        // 已在下载同一版本：不重复起线程，仅确保前台通知在位。
        if (workerRunning && status == STATUS_DOWNLOADING &&
            currentUrl == url && currentVersionCode == versionCode
        ) {
            if (!isForeground) startForegroundCompat() else updateProgressNotification()
            return START_NOT_STICKY
        }

        // 正在下载别的版本：先请求旧任务取消并等它退场（disconnect 后通常毫秒级退出）。
        if (workerRunning) {
            cancelRequested = true
            try {
                activeConnection?.disconnect()
            } catch (_: Throwable) {
            }
            try {
                worker?.join(1000)
            } catch (_: InterruptedException) {
            }
        }

        val gen = ++generation
        cancelRequested = false
        received = 0
        total = -1
        error = null
        currentUrl = url
        currentVersionCode = versionCode
        status = STATUS_DOWNLOADING

        // 必须在 onStartCommand 尽早进入前台（startForegroundService 5 秒硬性要求）。
        if (!isForeground) startForegroundCompat() else updateProgressNotification()

        workerRunning = true
        val thread = Thread({
            try {
                download(gen, url, versionCode, versionName, apkPath, metaPath)
            } catch (t: Throwable) {
                Log.e(TAG, "更新下载线程异常", t)
                if (gen == generation) {
                    finishFailed(gen, t.message ?: "下载异常")
                }
            } finally {
                if (gen == generation) workerRunning = false
            }
        }, "feathernote-update-download")
        worker = thread
        thread.start()
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        if (isForeground) stopForegroundRemove()
        super.onDestroy()
    }

    // ── 下载主流程 ────────────────────────────────────────────────────────

    private fun download(
        gen: Int,
        url: String,
        versionCode: Int,
        versionName: String,
        apkPath: String,
        metaPath: String,
    ) {
        val apkFile = File(apkPath)
        apkFile.parentFile?.mkdirs()
        val partFile = File("$apkPath.part")
        val partMetaFile = File("$apkPath.part.json")
        val metaFile = File(metaPath)
        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
        val wakeLock = pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "feathernote:update_download")
        wakeLock?.setReferenceCounted(false)
        var connection: HttpURLConnection? = null

        try {
            wakeLock?.acquire(WAKE_LOCK_TIMEOUT_MS)

            // 断点续传：只复用「同 URL + 同 versionCode」的残留 .part 文件。
            var existing = 0L
            var savedTotal = -1L
            if (partFile.exists()) {
                val saved = readPartMeta(partMetaFile)
                if (saved != null && saved.first == url && saved.second == versionCode && partFile.length() > 0) {
                    existing = partFile.length()
                    savedTotal = saved.third
                    if (savedTotal > 0 && existing > savedTotal) {
                        partFile.delete()
                        existing = 0
                        savedTotal = -1
                    }
                } else {
                    partFile.delete()
                    partMetaFile.delete()
                }
            }
            if (cancelRequested || gen != generation) throw CancelledException()

            // 本地分片已完整（上次写完但没来得及改名）：直接收尾。
            if (existing > 0 && savedTotal > 0 && existing == savedTotal) {
                received = existing
                total = existing
                finalizeApk(gen, apkFile, partFile, partMetaFile, metaFile, url, versionCode, versionName)
                return
            }

            val resolved = resolveConnection(url, existing, savedTotal, gen, partFile, partMetaFile)
            connection = resolved.connection
            val startOffset = resolved.startOffset
            val finalTotal = resolved.totalBytes

            if (cancelRequested || gen != generation) throw CancelledException()

            received = startOffset
            total = finalTotal
            // 先记住总量：即使进程被杀，下次也能据此校验续传分片。
            savePartMeta(partMetaFile, url, versionCode, finalTotal)
            if (gen == generation) updateProgressNotification()

            FileOutputStream(partFile, startOffset > 0).use { out ->
                resolved.connection.inputStream.use { input ->
                    val buf = ByteArray(64 * 1024)
                    var lastNotify = 0L
                    while (true) {
                        if (cancelRequested || gen != generation) throw CancelledException()
                        val n = input.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                        received += n
                        val now = SystemClock.elapsedRealtime()
                        if (now - lastNotify >= 400L) {
                            lastNotify = now
                            if (gen == generation) updateProgressNotification()
                        }
                    }
                    out.flush()
                }
            }
            try {
                resolved.connection.disconnect()
            } catch (_: Throwable) {
            }
            connection = null
            activeConnection = null

            if (finalTotal > 0 && received != finalTotal) {
                // 保留 .part 与元数据，下次点击更新可续传。
                throw IOException("下载中断（$received/$finalTotal 字节），请重试")
            }
            if (received <= 0) throw IOException("下载失败：未收到数据")
            if (gen != generation) return

            finalizeApk(gen, apkFile, partFile, partMetaFile, metaFile, url, versionCode, versionName)
        } catch (e: CancelledException) {
            if (gen == generation) finishCancelled(gen, partFile, partMetaFile)
        } catch (e: Throwable) {
            try {
                connection?.disconnect()
            } catch (_: Throwable) {
            }
            activeConnection = null
            if (gen == generation) {
                if (cancelRequested) {
                    finishCancelled(gen, partFile, partMetaFile)
                } else {
                    Log.w(TAG, "更新包下载失败：${e.message}")
                    finishFailed(gen, e.message ?: "下载失败")
                }
            }
        } finally {
            try {
                if (wakeLock?.isHeld == true) wakeLock.release()
            } catch (_: Throwable) {
            }
            activeConnection = null
        }
    }

    /** 解析重定向后的最终连接，并确定续传起始偏移与总大小。 */
    private fun resolveConnection(
        url: String,
        existing: Long,
        savedTotal: Long,
        gen: Int,
        partFile: File,
        partMetaFile: File,
    ): ResolvedConnection {
        var offset = existing
        var attempt = 0
        while (true) {
            attempt++
            val conn = openConnection(url, offset, gen)
            val code = conn.responseCode
            if (code == HttpURLConnection.HTTP_PARTIAL && offset > 0) {
                val rangeTotal = parseContentRangeTotal(conn.getHeaderField("Content-Range"))
                val len = conn.getHeaderField("Content-Length")?.toLongOrNull()
                val totalBytes = when {
                    rangeTotal != null && rangeTotal > 0L -> rangeTotal
                    len != null && len > 0L -> offset + len
                    savedTotal > 0L -> savedTotal
                    else -> -1L
                }
                return ResolvedConnection(conn, offset, totalBytes)
            }
            if (code == HttpURLConnection.HTTP_PARTIAL && offset == 0L) {
                val rangeTotal = parseContentRangeTotal(conn.getHeaderField("Content-Range"))
                return ResolvedConnection(conn, 0L, rangeTotal ?: -1L)
            }
            if (code == HttpURLConnection.HTTP_OK) {
                // 服务端忽略了 Range（返回 200 = 整包）：丢弃已有序分片、从头写。
                val len = conn.getHeaderField("Content-Length")?.toLongOrNull()
                return ResolvedConnection(
                    conn,
                    if (offset > 0) 0L else offset,
                    if (len != null && len > 0) len else -1L,
                )
            }
            if (code == 416 && offset > 0 && attempt == 1) {
                // 区间失效：清掉分片后从头重试一次。
                try {
                    conn.disconnect()
                } catch (_: Throwable) {
                }
                activeConnection = null
                partFile.delete()
                partMetaFile.delete()
                offset = 0L
                continue
            }
            try {
                conn.disconnect()
            } catch (_: Throwable) {
            }
            activeConnection = null
            throw IOException("下载失败：HTTP $code")
        }
    }

    /** 打开（并跟随最多 5 次重定向的）HTTP 连接。 */
    private fun openConnection(url: String, rangeStart: Long, gen: Int): HttpURLConnection {
        var current = URL(url)
        var redirects = 0
        while (true) {
            if (cancelRequested || gen != generation) throw CancelledException()
            val conn = (current.openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                requestMethod = "GET"
                setRequestProperty("User-Agent", "FeatherNote-UpdateDownloader")
                // 禁止压缩：保证 Content-Length / Range 偏移是真实字节数。
                setRequestProperty("Accept-Encoding", "identity")
                if (rangeStart > 0) setRequestProperty("Range", "bytes=$rangeStart-")
            }
            activeConnection = conn
            val code = conn.responseCode
            if (code in 300..308 && code != 304 && redirects < 5) {
                val location = conn.getHeaderField("Location")
                try {
                    conn.disconnect()
                } catch (_: Throwable) {
                }
                activeConnection = null
                if (location.isNullOrEmpty()) throw IOException("下载失败：重定向缺少 Location")
                current = URL(current, location)
                redirects++
                continue
            }
            return conn
        }
    }

    /** 落盘：`.part` 改名为正式 APK、写缓存元数据、发完成通知并停止服务。 */
    private fun finalizeApk(
        gen: Int,
        apkFile: File,
        partFile: File,
        partMetaFile: File,
        metaFile: File,
        url: String,
        versionCode: Int,
        versionName: String,
    ) {
        if (gen != generation) return
        if (apkFile.exists()) apkFile.delete()
        val renamed = partFile.renameTo(apkFile)
        if (!renamed) {
            partFile.copyTo(apkFile, overwrite = true)
            partFile.delete()
        }
        partMetaFile.delete()
        val size = apkFile.length()
        try {
            metaFile.writeText(
                JSONObject().apply {
                    put("versionCode", versionCode)
                    put("downloadUrl", url)
                    put("size", size)
                }.toString()
            )
        } catch (e: Throwable) {
            Log.w(TAG, "写入更新包缓存元数据失败（仅影响下次复用）：${e.message}")
        }
        status = STATUS_COMPLETED
        received = size
        total = size
        error = null
        workerRunning = false
        showCompletedNotification(apkFile, versionName)
        stopSelf()
    }

    private fun finishCancelled(gen: Int, partFile: File, partMetaFile: File) {
        if (gen != generation) return
        try {
            partFile.delete()
        } catch (_: Throwable) {
        }
        try {
            partMetaFile.delete()
        } catch (_: Throwable) {
        }
        status = STATUS_CANCELLED
        error = null
        received = 0
        total = -1
        workerRunning = false
        stopForegroundRemove()
        stopSelf()
    }

    private fun finishFailed(gen: Int, message: String) {
        if (gen != generation) return
        status = STATUS_FAILED
        error = message
        workerRunning = false
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            val builder = newNotificationBuilder()
            builder.setContentTitle("更新下载失败")
                .setContentText(message)
                .setSmallIcon(android.R.drawable.stat_notify_error)
                .setOngoing(false)
                .setAutoCancel(true)
            buildOpenAppPendingIntent()?.let { builder.setContentIntent(it) }
            stopForegroundDetach()
            nm?.notify(NOTIFICATION_ID, builder.build())
        } catch (_: Throwable) {
            stopForegroundRemove()
        }
        stopSelf()
    }

    // ── 分片元数据 ────────────────────────────────────────────────────────

    /** 读取 `.part.json`：返回 (url, versionCode, total)。 */
    private fun readPartMeta(file: File): Triple<String, Int, Long>? {
        return try {
            if (!file.exists()) return null
            val obj = JSONObject(file.readText())
            val url = obj.optString("url", "")
            if (url.isEmpty()) return null
            Triple(url, obj.optInt("versionCode", 0), obj.optLong("total", -1L))
        } catch (_: Throwable) {
            null
        }
    }

    private fun savePartMeta(file: File, url: String, versionCode: Int, totalBytes: Long) {
        try {
            file.writeText(
                JSONObject().apply {
                    put("url", url)
                    put("versionCode", versionCode)
                    put("total", totalBytes)
                }.toString()
            )
        } catch (_: Throwable) {
        }
    }

    private fun parseContentRangeTotal(header: String?): Long? {
        if (header.isNullOrEmpty()) return null
        val slash = header.lastIndexOf('/')
        if (slash < 0) return null
        val raw = header.substring(slash + 1).trim()
        if (raw == "*") return null
        return raw.toLongOrNull()
    }

    // ── 通知 ──────────────────────────────────────────────────────────────

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(NotificationManager::class.java) ?: return
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "应用更新下载",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "后台下载应用更新包时显示进度"
            setShowBadge(false)
            enableVibration(false)
            setSound(null, null)
        }
        nm.createNotificationChannel(channel)
    }

    @Suppress("DEPRECATION")
    private fun newNotificationBuilder(): Notification.Builder =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            Notification.Builder(this)
        }

    @Suppress("DEPRECATION")
    private fun buildProgressNotification(): Notification {
        val builder = newNotificationBuilder()
        val pct = if (total > 0) ((received * 100L) / total).toInt().coerceIn(0, 100) else 0
        val text = if (total > 0) {
            "已下载 $pct%（${formatBytes(received)} / ${formatBytes(total)}）"
        } else {
            "正在下载…"
        }
        builder.setContentTitle("正在下载更新")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setProgress(100, pct, total <= 0)
        buildOpenAppPendingIntent()?.let { builder.setContentIntent(it) }
        return builder.build()
    }

    private fun updateProgressNotification() {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            nm.notify(NOTIFICATION_ID, buildProgressNotification())
        } catch (e: Throwable) {
            Log.w(TAG, "更新下载进度通知失败：${e.message}")
        }
    }

    private fun startForegroundCompat() {
        val notification = buildProgressNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        isForeground = true
    }

    private fun showCompletedNotification(apkFile: File, versionName: String) {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            val builder = newNotificationBuilder()
            builder.setContentTitle("更新下载完成")
                .setContentText(
                    if (versionName.isNotEmpty()) {
                        "声羽 v$versionName 已下载完成，点击安装"
                    } else {
                        "更新包已下载完成，点击安装"
                    }
                )
                .setSmallIcon(android.R.drawable.stat_sys_download_done)
                .setOngoing(false)
                .setAutoCancel(true)
            val pending = buildInstallPendingIntent(apkFile) ?: buildOpenAppPendingIntent()
            if (pending != null) builder.setContentIntent(pending)
            stopForegroundDetach()
            nm?.notify(NOTIFICATION_ID, builder.build())
        } catch (e: Throwable) {
            Log.w(TAG, "更新完成通知失败：${e.message}")
            stopForegroundRemove()
        }
    }

    private fun stopForegroundDetach() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_DETACH)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(false)
        }
        isForeground = false
    }

    private fun stopForegroundRemove() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        isForeground = false
        try {
            (getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager)?.cancel(NOTIFICATION_ID)
        } catch (_: Throwable) {
        }
    }

    private fun pendingFlags(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }

    /** 点击「更新下载完成」通知：直接拉起系统包安装器（FileProvider content:// URI）。 */
    private fun buildInstallPendingIntent(apkFile: File): PendingIntent? {
        if (!apkFile.exists()) return null
        return try {
            val uri = FileProvider.getUriForFile(this, FILE_PROVIDER_AUTHORITY, apkFile)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            PendingIntent.getActivity(this, NOTIFICATION_ID, intent, pendingFlags())
        } catch (e: Throwable) {
            Log.w(TAG, "构造安装 Intent 失败：${e.message}")
            null
        }
    }

    /** 点击进度 / 失败通知：回到 App。 */
    private fun buildOpenAppPendingIntent(): PendingIntent? {
        val launch = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        } ?: return null
        return PendingIntent.getActivity(this, NOTIFICATION_ID + 1, launch, pendingFlags())
    }

    private fun formatBytes(bytes: Long): String {
        if (bytes <= 0) return "0 B"
        return when {
            bytes < 1024 -> "$bytes B"
            bytes < 1024 * 1024 -> String.format(Locale.US, "%.1f KB", bytes / 1024.0)
            else -> String.format(Locale.US, "%.1f MB", bytes / (1024.0 * 1024.0))
        }
    }

    // ── 内部类型 ──────────────────────────────────────────────────────────

    private data class ResolvedConnection(
        val connection: HttpURLConnection,
        val startOffset: Long,
        val totalBytes: Long,
    )

    private class CancelledException : IOException("已取消")
}
