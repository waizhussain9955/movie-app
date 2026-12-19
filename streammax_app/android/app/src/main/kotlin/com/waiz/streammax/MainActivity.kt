package com.waiz.streammax

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.pm.PackageManager
import android.os.Build
import android.os.StatFs
import android.view.KeyEvent
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.google.android.gms.cast.MediaInfo
import com.google.android.gms.cast.MediaLoadRequestData
import com.google.android.gms.cast.MediaMetadata
import com.google.android.gms.cast.framework.CastContext
import com.google.android.gms.cast.framework.CastSession
import com.google.android.gms.cast.framework.SessionManagerListener
import com.google.android.gms.common.images.WebImage
import androidx.mediarouter.app.MediaRouteChooserDialogFragment
import androidx.mediarouter.media.MediaRouteSelector
import com.google.android.gms.cast.CastMediaControlIntent
import java.io.File
import kotlin.math.roundToInt

class MainActivity : FlutterFragmentActivity() {
    private val UPDATER_CHANNEL = "com.waiz.streammax/updater"
    private val AUDIO_CHANNEL = "com.waiz.streammax/audio"
    private val NETWORK_CHANNEL = "com.waiz.streammax/network"
    private val STORAGE_CHANNEL = "com.waiz.streammax/storage"
    private val DOWNLOAD_CHANNEL = "com.waiz.streammax/download_service"
    private val CAST_CHANNEL = "com.waiz.streammax/cast"

    // Media waiting for a Cast session to connect.
    private var pendingCast: Map<String, Any?>? = null
    private var castListener: SessionManagerListener<CastSession>? = null

    private var audioChannel: MethodChannel? = null
    private var interceptVolumeKeys = false
    private var volumeReceiver: BroadcastReceiver? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // 1. Updater channel (APK installation)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPDATER_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "installApk" -> {
                    val filePath = call.argument<String>("filePath")
                    if (filePath != null) {
                        try {
                            val file = File(filePath)
                            if (file.exists()) {
                                val intent = Intent(Intent.ACTION_VIEW).apply {
                                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION
                                    val uri: Uri = FileProvider.getUriForFile(
                                        this@MainActivity,
                                        "${packageName}.fileprovider",
                                        file
                                    )
                                    setDataAndType(uri, "application/vnd.android.package-archive")
                                }
                                startActivity(intent)
                                result.success(true)
                            } else {
                                result.error("FILE_NOT_FOUND", "APK file does not exist at $filePath", null)
                            }
                        } catch (e: Exception) {
                            result.error("INSTALL_ERROR", e.localizedMessage, null)
                        }
                    } else {
                        result.error("INVALID_ARG", "filePath is required", null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 2. Hardware Audio & Volume channel
        val audioMgr = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        audioChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, AUDIO_CHANNEL).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "getVolume" -> {
                        val current = audioMgr.getStreamVolume(AudioManager.STREAM_MUSIC)
                        val max = audioMgr.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                        val percent = if (max > 0) current.toDouble() / max.toDouble() else 1.0
                        result.success(percent)
                    }
                    "setVolume" -> {
                        val vol = call.argument<Double>("volume") ?: 1.0
                        val max = audioMgr.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                        val target = (vol.coerceIn(0.0, 1.0) * max).roundToInt()
                        audioMgr.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
                        val current = audioMgr.getStreamVolume(AudioManager.STREAM_MUSIC)
                        val percent = if (max > 0) current.toDouble() / max.toDouble() else 1.0
                        result.success(percent)
                    }
                    "keepScreenOn" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        runOnUiThread {
                            if (enabled) {
                                window.addFlags(
                                    android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                                )
                            } else {
                                window.clearFlags(
                                    android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                                )
                            }
                        }
                        result.success(true)
                    }
                    "setInterceptVolumeKeys" -> {
                        interceptVolumeKeys = call.argument<Boolean>("enabled") ?: false
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        registerVolumeReceiver()

        // 3. Network & Cast channel (Wi-Fi check + native Cast settings)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NETWORK_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isWifiConnected" -> {
                    val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                    val net = cm?.activeNetwork
                    val caps = if (net != null) cm.getNetworkCapabilities(net) else null
                    val isWifi = caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true ||
                        caps?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) == true
                    result.success(isWifi)
                }
                "openCastSettings" -> {
                    try {
                        val intent = Intent(android.provider.Settings.ACTION_CAST_SETTINGS).apply {
                            flags = Intent.FLAG_ACTIVITY_NEW_TASK
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 4. Storage capacity channel (Scoped internal storage free bytes)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, STORAGE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getAvailableBytes" -> {
                    try {
                        val stat = StatFs(filesDir.absolutePath)
                        result.success(stat.availableBytes)
                    } catch (e: Exception) {
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 5. Background download foreground-service channel.
        // Keeps the existing Dart DownloadService alive in the background;
        // no download/server logic lives here.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DOWNLOAD_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    requestNotificationPermissionIfNeeded()
                    DownloadForegroundService.start(
                        this,
                        call.argument<String>("title") ?: "Downloading",
                        call.argument<String>("text")
                            ?: "StreamMax is downloading in the background",
                        call.argument<Int>("progress") ?: -1
                    )
                    result.success(true)
                }
                "update" -> {
                    DownloadForegroundService.update(
                        this,
                        call.argument<String>("title") ?: "Downloading",
                        call.argument<String>("text")
                            ?: "StreamMax is downloading in the background",
                        call.argument<Int>("progress") ?: -1
                    )
                    result.success(true)
                }
                "stop" -> {
                    DownloadForegroundService.stop(this)
                    result.success(true)
                }
                "requestBatteryExemption" -> {
                    // Ask Android to exempt StreamMax from battery
                    // optimization so background downloads survive OEM
                    // battery savers. No-op if already exempt.
                    try {
                        val pm = getSystemService(Context.POWER_SERVICE)
                            as android.os.PowerManager
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
                            !pm.isIgnoringBatteryOptimizations(packageName)
                        ) {
                            val intent = Intent(
                                android.provider.Settings
                                    .ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS
                            ).apply {
                                data = Uri.parse("package:$packageName")
                            }
                            startActivity(intent)
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 6. Google Cast channel. Dart sends a direct stream URL
        // (.m3u8/.mp4); we show the device picker and load the media
        // on the TV once the session connects.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CAST_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "cast" -> {
                    try {
                        val media = mapOf<String, Any?>(
                            "url" to call.argument<String>("url"),
                            "title" to call.argument<String>("title"),
                            "poster" to call.argument<String>("poster"),
                            "contentType" to call.argument<String>("contentType"),
                            "positionMs" to (call.argument<Number>("positionMs")?.toLong() ?: 0L)
                        )
                        val castContext = CastContext.getSharedInstance(this)
                        val session = castContext.sessionManager.currentCastSession
                        if (session != null && session.isConnected) {
                            loadCastMedia(session, media)
                            result.success("playing")
                        } else {
                            pendingCast = media
                            ensureCastListener(castContext)
                            showCastPicker()
                            result.success("picker")
                        }
                    } catch (e: Exception) {
                        result.success("error:${e.message}")
                    }
                }
                "stop" -> {
                    try {
                        CastContext.getSharedInstance(this)
                            .sessionManager.endCurrentSession(true)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 7. Foreground push display. FCM does not show a tray
        // notification while the app is open, so Dart asks us to post
        // one natively with the StreamMax icon.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.waiz.streammax/push").setMethodCallHandler { call, result ->
            if (call.method == "show") {
                try {
                    val title = call.argument<String>("title") ?: "StreamMax"
                    val body = call.argument<String>("body") ?: ""
                    val manager = getSystemService(Context.NOTIFICATION_SERVICE)
                        as NotificationManager
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                        manager.getNotificationChannel("streammax_push") == null
                    ) {
                        manager.createNotificationChannel(
                            NotificationChannel(
                                "streammax_push",
                                "Notifications",
                                NotificationManager.IMPORTANCE_HIGH
                            )
                        )
                    }
                    val openIntent = Intent(this, MainActivity::class.java).apply {
                        flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or
                            Intent.FLAG_ACTIVITY_CLEAR_TOP
                    }
                    val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                    } else {
                        PendingIntent.FLAG_UPDATE_CURRENT
                    }
                    val notification = androidx.core.app.NotificationCompat.Builder(
                        this, "streammax_push"
                    )
                        .setSmallIcon(R.drawable.ic_stat_streammax)
                        .setColor(0xFFD81E26.toInt())
                        .setColorized(true)
                        .setLargeIcon(
                            android.graphics.BitmapFactory.decodeResource(
                                resources, R.mipmap.ic_launcher
                            )
                        )
                        .setContentTitle(title)
                        .setContentText(body)
                        .setStyle(
                            androidx.core.app.NotificationCompat.BigTextStyle()
                                .bigText(body)
                        )
                        .setContentIntent(
                            PendingIntent.getActivity(this, 1, openIntent, pendingFlags)
                        )
                        .setAutoCancel(true)
                        .setPriority(
                            androidx.core.app.NotificationCompat.PRIORITY_HIGH
                        )
                        .build()
                    manager.notify(
                        (System.currentTimeMillis() % Int.MAX_VALUE).toInt(),
                        notification
                    )
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            } else {
                result.notImplemented()
            }
        }
    }

    private fun ensureCastListener(castContext: CastContext) {
        if (castListener != null) return
        val listener = object : SessionManagerListener<CastSession> {
            override fun onSessionStarted(session: CastSession, sessionId: String) {
                pendingCast?.let { loadCastMedia(session, it) }
                pendingCast = null
            }
            override fun onSessionResumed(session: CastSession, wasSuspended: Boolean) {
                pendingCast?.let { loadCastMedia(session, it) }
                pendingCast = null
            }
            override fun onSessionStarting(session: CastSession) {}
            override fun onSessionStartFailed(session: CastSession, error: Int) {
                pendingCast = null
            }
            override fun onSessionEnding(session: CastSession) {}
            override fun onSessionEnded(session: CastSession, error: Int) {}
            override fun onSessionResuming(session: CastSession, sessionId: String) {}
            override fun onSessionResumeFailed(session: CastSession, error: Int) {}
            override fun onSessionSuspended(session: CastSession, reason: Int) {}
        }
        castListener = listener
        castContext.sessionManager.addSessionManagerListener(
            listener, CastSession::class.java
        )
    }

    private fun showCastPicker() {
        val selector = MediaRouteSelector.Builder()
            .addControlCategory(
                CastMediaControlIntent.categoryForCast(
                    CastMediaControlIntent.DEFAULT_MEDIA_RECEIVER_APPLICATION_ID
                )
            )
            .build()
        val dialog = MediaRouteChooserDialogFragment()
        dialog.routeSelector = selector
        dialog.show(supportFragmentManager, "cast_picker")
    }

    private fun loadCastMedia(session: CastSession, media: Map<String, Any?>) {
        val url = media["url"] as? String ?: return
        val metadata = MediaMetadata(MediaMetadata.MEDIA_TYPE_MOVIE).apply {
            putString(MediaMetadata.KEY_TITLE, media["title"] as? String ?: "StreamMax")
            (media["poster"] as? String)?.let {
                if (it.isNotEmpty()) addImage(WebImage(Uri.parse(it)))
            }
        }
        val mediaInfo = MediaInfo.Builder(url)
            .setStreamType(MediaInfo.STREAM_TYPE_BUFFERED)
            .setContentType(media["contentType"] as? String ?: "video/mp4")
            .setMetadata(metadata)
            .build()
        val request = MediaLoadRequestData.Builder()
            .setMediaInfo(mediaInfo)
            .setAutoplay(true)
            .setCurrentTime(media["positionMs"] as? Long ?: 0L)
            .build()
        session.remoteMediaClient?.load(request)
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val granted = ContextCompat.checkSelfPermission(
            this, Manifest.permission.POST_NOTIFICATIONS
        ) == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                4712
            )
        }
    }

    private fun registerVolumeReceiver() {
        if (volumeReceiver != null) return
        volumeReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action == "android.media.VOLUME_CHANGED_ACTION") {
                    val audioMgr = getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
                    val current = audioMgr.getStreamVolume(AudioManager.STREAM_MUSIC)
                    val max = audioMgr.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                    val percent = if (max > 0) current.toDouble() / max.toDouble() else 1.0
                    runOnUiThread {
                        audioChannel?.invokeMethod("onVolumeChanged", percent)
                    }
                }
            }
        }
        val filter = IntentFilter("android.media.VOLUME_CHANGED_ACTION")
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(volumeReceiver, filter, Context.RECEIVER_EXPORTED)
            } else {
                registerReceiver(volumeReceiver, filter)
            }
        } catch (e: Exception) {
            try {
                registerReceiver(volumeReceiver, filter)
            } catch (e2: Exception) {}
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (interceptVolumeKeys) {
            val keyCode = event.keyCode
            if (keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) {
                if (event.action == KeyEvent.ACTION_DOWN) {
                    val audioMgr = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                    val direction = if (keyCode == KeyEvent.KEYCODE_VOLUME_UP) AudioManager.ADJUST_RAISE else AudioManager.ADJUST_LOWER
                    audioMgr.adjustStreamVolume(AudioManager.STREAM_MUSIC, direction, 0)
                    val current = audioMgr.getStreamVolume(AudioManager.STREAM_MUSIC)
                    val max = audioMgr.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                    val percent = if (max > 0) current.toDouble() / max.toDouble() else 1.0
                    runOnUiThread {
                        audioChannel?.invokeMethod("onVolumeChanged", percent)
                    }
                }
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onDestroy() {
        volumeReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (e: Exception) {}
            volumeReceiver = null
        }
        super.onDestroy()
    }
}
