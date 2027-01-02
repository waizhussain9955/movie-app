package com.waiz.streammax.tv

import android.app.DownloadManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Environment
import androidx.core.content.FileProvider
import java.io.File
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.view.KeyEvent
import android.view.MotionEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var playerActive = false
    private var menuMode = false
    private var menuX = 0.56f
    private var menuY = 0.92f
    private var updateDownloading = false
    private var updateDownloadId = -1L
    private var updateStatus = "idle"
    private var updateReason = 0
    private var installLaunchedId = -1L
    private var installLaunchedAt = 0L

    private fun updateFile(): File =
        File(
            getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: filesDir,
            "StreamMaxTV.apk"
        )

    private fun tapAt(x: Float, y: Float) {
        val decor = window.decorView
        val t = SystemClock.uptimeMillis()
        val down = MotionEvent.obtain(t, t, MotionEvent.ACTION_DOWN, x, y, 0)
        val up = MotionEvent.obtain(t, t + 80, MotionEvent.ACTION_UP, x, y, 0)
        try {
            decor.dispatchTouchEvent(down)
            decor.dispatchTouchEvent(up)
        } finally {
            down.recycle()
            up.recycle()
        }
    }

    // Opens the system install screen for the downloaded APK. Automatic
    // callers (download receiver + progress poll) are de-duplicated for the
    // same download so the installer is not launched twice; a user pressing
    // Update again after cancelling install passes force = true.
    private fun launchInstall(id: Long, force: Boolean = false): Boolean {
        return try {
            val file = updateFile()
            if (!file.exists()) return false
            val now = SystemClock.elapsedRealtime()
            if (!force && id > 0 && id == installLaunchedId && now - installLaunchedAt < 15000) return true
            val uri = FileProvider.getUriForFile(this, packageName + ".fileprovider", file)
            startActivity(Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            })
            installLaunchedId = id
            installLaunchedAt = now
            // Persisted so reopening the app (including the first launch
            // after a successful update) does not relaunch the installer
            // for a download whose install screen was already shown.
            getSharedPreferences("tv_update", Context.MODE_PRIVATE).edit().putLong("install_launched_id", id).apply()
            true
        } catch (e: Exception) { false }
    }

    // Real DownloadManager progress for the in-app update dialog.
    private fun queryUpdate(): Map<String, Any> {
        return try {
            queryUpdateInner()
        } catch (e: Exception) {
            mapOf("status" to updateStatus, "downloaded" to 0L, "total" to -1L, "reason" to updateReason)
        }
    }

    private fun queryUpdateInner(): Map<String, Any> {
        var id = updateDownloadId
        if (id <= 0) id = getSharedPreferences("tv_update", Context.MODE_PRIVATE).getLong("download_id", -1)
        if (id <= 0) return mapOf("status" to "idle", "downloaded" to 0L, "total" to -1L, "reason" to 0)
        updateDownloadId = id
        val dm = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
        val q = dm.query(DownloadManager.Query().setFilterById(id))
        if (q == null || !q.moveToFirst()) {
            q?.close()
            updateDownloading = false
            updateStatus = "idle"
            return mapOf("status" to "idle", "downloaded" to 0L, "total" to -1L, "reason" to 0)
        }
        val status = q.getInt(q.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS))
        val downloaded = q.getLong(q.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR))
        val total = q.getLong(q.getColumnIndexOrThrow(DownloadManager.COLUMN_TOTAL_SIZE_BYTES))
        val reason = q.getInt(q.getColumnIndexOrThrow(DownloadManager.COLUMN_REASON))
        q.close()
        updateReason = reason
        updateStatus = when (status) {
            DownloadManager.STATUS_PENDING -> "pending"
            DownloadManager.STATUS_RUNNING -> "running"
            DownloadManager.STATUS_PAUSED -> "paused"
            DownloadManager.STATUS_SUCCESSFUL -> "successful"
            DownloadManager.STATUS_FAILED -> "failed"
            else -> "idle"
        }
        if (status == DownloadManager.STATUS_SUCCESSFUL || status == DownloadManager.STATUS_FAILED) {
            updateDownloading = false
        }
        return mapOf("status" to updateStatus, "downloaded" to downloaded, "total" to total, "reason" to reason)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "streammax_tv/remote")
        try {
            val pid = getSharedPreferences("tv_update", Context.MODE_PRIVATE).getLong("download_id", -1)
            if (pid > 0) {
                updateDownloadId = pid
                val dm0 = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
                val q0 = dm0.query(DownloadManager.Query().setFilterById(pid))
                val st0 = if (q0 != null && q0.moveToFirst()) q0.getInt(q0.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS)) else -1
                q0?.close()
                when (st0) {
                    DownloadManager.STATUS_SUCCESSFUL -> {
                        updateStatus = "successful"
                        val launched = getSharedPreferences("tv_update", Context.MODE_PRIVATE).getLong("install_launched_id", -1)
                        if (launched == pid) {
                            // Install screen was already shown for this download
                            // (cancelled, or this is the first launch after the
                            // update installed): do not relaunch the installer.
                            getSharedPreferences("tv_update", Context.MODE_PRIVATE).edit().remove("download_id").apply()
                        } else if (updateFile().exists()) {
                            // Download finished while the app was closed: open install.
                            launchInstall(pid)
                        }
                    }
                    DownloadManager.STATUS_PENDING,
                    DownloadManager.STATUS_RUNNING,
                    DownloadManager.STATUS_PAUSED -> {
                        // Still downloading in DownloadManager; progress polling
                        // in the update dialog picks it up from here.
                        updateDownloading = true
                        updateStatus = "running"
                    }
                    else -> {
                        updateDownloadId = -1
                        updateStatus = "idle"
                        getSharedPreferences("tv_update", Context.MODE_PRIVATE).edit().remove("download_id").apply()
                    }
                }
            }
        } catch (e: Exception) {}
        channel?.setMethodCallHandler { call, result ->
            if (call.method == "deviceName") {
                result.success("${Build.MANUFACTURER} ${Build.MODEL}")
            } else if (call.method == "playerActive") {
                playerActive = call.arguments as? Boolean ?: false
                menuMode = false
                result.success(true)
            } else if (call.method == "openUpdate") {
                val url = call.arguments as? String ?: ""
                var ok = false
                try {
                    if (updateDownloading) {
                        // A stale flag must not block a new download
                        // forever if DownloadManager lost the old one.
                        val st = queryUpdate()["status"] as? String
                        if (st == "idle" || st == "failed") updateDownloading = false
                    }
                    if (updateDownloading) {
                        // A download is already running (e.g. app was reopened
                        // mid-download): the dialog polls its real progress.
                        ok = true
                    } else if (updateStatus == "successful" && updateFile().exists()) {
                        // Already downloaded and install was cancelled: reopen
                        // the install screen instead of downloading again.
                        ok = launchInstall(updateDownloadId, force = true)
                    } else if (url.startsWith("https://github.com/") || url.startsWith("https://release-assets.githubusercontent.com/") || url.startsWith("https://9771.help/") || url.startsWith("https://www.9771.help/")) {
                        updateDownloading = true
                        updateStatus = "pending"
                        updateReason = 0
                        val file = updateFile()
                        if (file.exists()) file.delete()
                        val req = DownloadManager.Request(Uri.parse(url))
                            .setTitle("StreamMax TV update")
                            .setDescription("Downloading update")
                            .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                            .setDestinationInExternalFilesDir(this, Environment.DIRECTORY_DOWNLOADS, "StreamMaxTV.apk")
                            .setMimeType("application/vnd.android.package-archive")
                        val dm = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
                        var id = -1L
                        val receiver = object : BroadcastReceiver() {
                            override fun onReceive(c: Context, i: Intent) {
                                if (i.getLongExtra(DownloadManager.EXTRA_DOWNLOAD_ID, -1) != id) return
                                try { unregisterReceiver(this) } catch (e: Exception) {}
                                val q = dm.query(DownloadManager.Query().setFilterById(id))
                                var success = false
                                if (q != null && q.moveToFirst()) {
                                    success = q.getInt(q.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS)) == DownloadManager.STATUS_SUCCESSFUL
                                    updateReason = q.getInt(q.getColumnIndexOrThrow(DownloadManager.COLUMN_REASON))
                                }
                                q?.close()
                                updateDownloading = false
                                updateStatus = if (success) "successful" else "failed"
                                if (!success || !file.exists()) { android.widget.Toast.makeText(this@MainActivity, "Update download failed", android.widget.Toast.LENGTH_LONG).show(); return }
                                launchInstall(id)
                            }
                        }
                        if (Build.VERSION.SDK_INT >= 33) registerReceiver(receiver, IntentFilter(DownloadManager.ACTION_DOWNLOAD_COMPLETE), Context.RECEIVER_NOT_EXPORTED)
                        else registerReceiver(receiver, IntentFilter(DownloadManager.ACTION_DOWNLOAD_COMPLETE))
                        id = dm.enqueue(req)
                        updateDownloadId = id
                        getSharedPreferences("tv_update", Context.MODE_PRIVATE).edit().putLong("download_id", id).apply()
                        if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
                            try { startActivity(Intent(android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + packageName))) } catch (e: Exception) {}
                        }
                        ok = true
                    }
                } catch (e: Exception) { ok = false; updateDownloading = false; updateStatus = "failed" }
                result.success(ok)
            } else if (call.method == "updateProgress") {
                result.success(queryUpdate())
            } else if (call.method == "installUpdate") {
                result.success(launchInstall(updateDownloadId))
            } else result.notImplemented()
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (playerActive && event.action == KeyEvent.ACTION_DOWN) {
            val repeatable = event.keyCode == KeyEvent.KEYCODE_DPAD_LEFT ||
                event.keyCode == KeyEvent.KEYCODE_DPAD_RIGHT ||
                event.keyCode == KeyEvent.KEYCODE_DPAD_UP ||
                event.keyCode == KeyEvent.KEYCODE_DPAD_DOWN
            if (event.repeatCount > 0 && !repeatable) {
                return super.dispatchKeyEvent(event)
            }
            if (event.keyCode == KeyEvent.KEYCODE_MENU || event.keyCode == KeyEvent.KEYCODE_0) {
                menuMode = !menuMode
                channel?.invokeMethod("menuPos", listOf(menuX, menuY, if (menuMode) 1.0f else 0.0f))
                return true
            }
            if (menuMode) {
                when (event.keyCode) {
                    KeyEvent.KEYCODE_DPAD_LEFT -> menuX = (menuX - 0.05f).coerceIn(0.03f, 0.97f)
                    KeyEvent.KEYCODE_DPAD_RIGHT -> menuX = (menuX + 0.05f).coerceIn(0.03f, 0.97f)
                    KeyEvent.KEYCODE_DPAD_UP -> menuY = (menuY - 0.05f).coerceIn(0.05f, 0.97f)
                    KeyEvent.KEYCODE_DPAD_DOWN -> menuY = (menuY + 0.05f).coerceIn(0.05f, 0.97f)
                    KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER -> {
                        val decor = window.decorView
                        tapAt(decor.width * menuX, decor.height * menuY)
                    }
                    KeyEvent.KEYCODE_BACK -> menuMode = false
                    else -> return super.dispatchKeyEvent(event)
                }
                channel?.invokeMethod("menuPos", listOf(menuX, menuY, if (menuMode) 1.0f else 0.0f))
                return true
            }
            val cmd = when (event.keyCode) {
                KeyEvent.KEYCODE_MEDIA_PAUSE -> "pause"
                KeyEvent.KEYCODE_MEDIA_PLAY -> "play"
                KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE,
                KeyEvent.KEYCODE_DPAD_CENTER,
                KeyEvent.KEYCODE_ENTER,
                KeyEvent.KEYCODE_NUMPAD_ENTER -> "toggle"
                KeyEvent.KEYCODE_DPAD_RIGHT -> "forward"
                KeyEvent.KEYCODE_DPAD_LEFT -> "back"
                KeyEvent.KEYCODE_DPAD_UP -> "volup"
                KeyEvent.KEYCODE_DPAD_DOWN -> "voldown"
                KeyEvent.KEYCODE_1, KeyEvent.KEYCODE_CAPTIONS -> "caption"
                KeyEvent.KEYCODE_2, KeyEvent.KEYCODE_LANGUAGE_SWITCH -> "language"
                KeyEvent.KEYCODE_3 -> "quality"
                else -> null
            }
            if (cmd == "caption" || cmd == "language" || cmd == "quality") {
                val decor = window.decorView
                val fx = when (cmd) { "caption" -> 0.56f; "language" -> 0.47f; else -> 0.78f }
                menuX = fx; menuY = 0.92f; menuMode = true
                channel?.invokeMethod("menuPos", listOf(menuX, menuY, 1.0f))
                tapAt(decor.width * fx, decor.height * 0.92f)
                return true
            }
            if (cmd != null && cmd != "toggle") {
                channel?.invokeMethod(cmd, null)
                return true
            }
            if (cmd != null) {
                val decor = window.decorView
                tapAt(decor.width / 2f, decor.height / 2f)
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }
}
