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

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "streammax_tv/remote")
        try {
            val pid = getSharedPreferences("tv_update", Context.MODE_PRIVATE).getLong("download_id", -1)
            if (pid > 0) {
                val dm0 = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
                val q0 = dm0.query(DownloadManager.Query().setFilterById(pid))
                val st0 = if (q0 != null && q0.moveToFirst()) q0.getInt(q0.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS)) else -1
                if (st0 == DownloadManager.STATUS_SUCCESSFUL) {
                    val f0 = File(getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS), "StreamMaxTV.apk")
                    if (f0.exists()) { val uri0 = FileProvider.getUriForFile(this, packageName + ".fileprovider", f0)
                        startActivity(Intent(Intent.ACTION_VIEW).apply { setDataAndType(uri0, "application/vnd.android.package-archive"); addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK) }) }
                }
                q0?.close()
                if (st0 == DownloadManager.STATUS_SUCCESSFUL || st0 == DownloadManager.STATUS_FAILED || st0 == -1)
                    getSharedPreferences("tv_update", Context.MODE_PRIVATE).edit().remove("download_id").apply()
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
                    if ((url.startsWith("https://github.com/") || url.startsWith("https://release-assets.githubusercontent.com/")) && !updateDownloading) {
                        updateDownloading = true
                        val file = File(getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS), "StreamMaxTV.apk")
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
                                val success = q != null && q.moveToFirst() && q.getInt(q.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS)) == DownloadManager.STATUS_SUCCESSFUL
                                q?.close()
                                updateDownloading = false
                                getSharedPreferences("tv_update", Context.MODE_PRIVATE).edit().remove("download_id").apply()
                                if (!success || !file.exists()) { android.widget.Toast.makeText(this@MainActivity, "Update download failed", android.widget.Toast.LENGTH_LONG).show(); return }
                                try {
                                    val uri = FileProvider.getUriForFile(this@MainActivity, packageName + ".fileprovider", file)
                                    val install = Intent(Intent.ACTION_VIEW).apply {
                                        setDataAndType(uri, "application/vnd.android.package-archive")
                                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                                    }
                                    startActivity(install)
                                } catch (e: Exception) {}
                            }
                        }
                        if (Build.VERSION.SDK_INT >= 33) registerReceiver(receiver, IntentFilter(DownloadManager.ACTION_DOWNLOAD_COMPLETE), Context.RECEIVER_NOT_EXPORTED)
                        else registerReceiver(receiver, IntentFilter(DownloadManager.ACTION_DOWNLOAD_COMPLETE))
                        id = dm.enqueue(req)
                        getSharedPreferences("tv_update", Context.MODE_PRIVATE).edit().putLong("download_id", id).apply()
                        if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
                            try { startActivity(Intent(android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + packageName))) } catch (e: Exception) {}
                        }
                        ok = true
                    }
                } catch (e: Exception) { ok = false; updateDownloading = false }
                result.success(ok)
            } else result.notImplemented()
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (playerActive && event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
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
                        val t = SystemClock.uptimeMillis()
                        decor.dispatchTouchEvent(MotionEvent.obtain(t, t, MotionEvent.ACTION_DOWN, decor.width * menuX, decor.height * menuY, 0))
                        decor.dispatchTouchEvent(MotionEvent.obtain(t, t + 80, MotionEvent.ACTION_UP, decor.width * menuX, decor.height * menuY, 0))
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
                val x = decor.width * fx
                val y = decor.height * 0.92f
                val t = SystemClock.uptimeMillis()
                decor.dispatchTouchEvent(MotionEvent.obtain(t, t, MotionEvent.ACTION_DOWN, x, y, 0))
                decor.dispatchTouchEvent(MotionEvent.obtain(t, t + 80, MotionEvent.ACTION_UP, x, y, 0))
                return true
            }
            if (cmd != null && cmd != "toggle") {
                channel?.invokeMethod(cmd, null)
                return true
            }
            if (cmd != null) {
                val decor = window.decorView
                val x = decor.width / 2f
                val y = decor.height / 2f
                val t = SystemClock.uptimeMillis()
                decor.dispatchTouchEvent(MotionEvent.obtain(t, t, MotionEvent.ACTION_DOWN, x, y, 0))
                decor.dispatchTouchEvent(MotionEvent.obtain(t, t + 80, MotionEvent.ACTION_UP, x, y, 0))
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }
}
