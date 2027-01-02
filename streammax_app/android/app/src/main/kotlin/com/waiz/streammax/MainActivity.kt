package com.waiz.streammax

import android.content.BroadcastReceiver
import android.content.Context
import android.content.DialogInterface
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
import android.os.Handler
import android.os.Looper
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
    private var pushChannel: MethodChannel? = null

    // Finding 127: foreground-notification tap carries routing data.
    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val data = HashMap<String, String>()
        intent.extras?.keySet()?.forEach { key ->
            if (key.startsWith("push_")) {
                data[key.removePrefix("push_")] =
                    intent.extras?.getString(key) ?: ""
            }
        }
        if (data.isNotEmpty()) {
            pushChannel?.invokeMethod("notificationTap", data)
        }
    }
    private val UPDATER_CHANNEL = "com.waiz.streammax/updater"
    private val AUDIO_CHANNEL = "com.waiz.streammax/audio"
    private val NETWORK_CHANNEL = "com.waiz.streammax/network"
    private val STORAGE_CHANNEL = "com.waiz.streammax/storage"
    private val DOWNLOAD_CHANNEL = "com.waiz.streammax/download_service"
    private val CAST_CHANNEL = "com.waiz.streammax/cast"

    // Media waiting for a Cast session to connect.
    private var pendingCast: Map<String, Any?>? = null
    private var pendingCastResult: MethodChannel.Result? = null
    private var castListener: SessionManagerListener<CastSession>? = null

    private var audioChannel: MethodChannel? = null
    private var interceptVolumeKeys = false
    private var volumeReceiver: BroadcastReceiver? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Finding 169: create the push channel at app start so
        // background FCM (manifest default channel) and foreground
        // notifications share one channel/importance.
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val manager = getSystemService(Context.NOTIFICATION_SERVICE)
                    as NotificationManager
                if (manager.getNotificationChannel("streammax_push") == null) {
                    manager.createNotificationChannel(
                        NotificationChannel(
                            "streammax_push",
                            "Notifications",
                            NotificationManager.IMPORTANCE_HIGH
                        )
                    )
                }
            }
        } catch (_: Exception) {
        }

        // 1. Updater channel (APK installation)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPDATER_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "installApk" -> {
                    val filePath = call.argument<String>("filePath")
                    if (filePath != null) {
                        try {
                            val file = File(filePath)
                            // Finding 67: only install .apk files from
                            // the app's own updates cache subfolder
                            // (canonical path, so ../ cannot escape).
                            // Anything else is refused, never handed
                            // to the package installer.
                            val updatesDir = File(cacheDir, "updates")
                                .canonicalFile
                            val canonical = file.canonicalFile
                            val allowed = canonical.name
                                .endsWith(".apk", ignoreCase = true) &&
                                canonical.path.startsWith(
                                    updatesDir.path + File.separator
                                )
                            if (!allowed) {
                                result.error(
                                    "INVALID_PATH",
                                    "APK path is not in the updates folder",
                                    null
                                )
                            } else if (file.exists()) {
                                // Finding 219: unknown-apps permission.
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                                    !packageManager.canRequestPackageInstalls()
                                ) {
                                    val settingsIntent = Intent(
                                        android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                        Uri.parse("package:$packageName")
                                    ).apply {
                                        flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                    }
                                    startActivity(settingsIntent)
                                    result.error(
                                        "INSTALL_PERMISSION",
                                        "Allow install from StreamMax, then tap Update again",
                                        null
                                    )
                                } else {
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
                                }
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
                    // Finding 167: scan all networks (VPN hides the
                    // underlying Wi-Fi from activeNetwork) and require
                    // NOT_METERED so a mobile hotspot does not count.
                    var isWifi = false
                    if (cm != null) {
                        for (network in cm.allNetworks) {
                            val caps = cm.getNetworkCapabilities(network)
                                ?: continue
                            val transportOk =
                                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
                            if (transportOk &&
                                caps.hasCapability(
                                    NetworkCapabilities.NET_CAPABILITY_NOT_METERED) &&
                                caps.hasCapability(
                                    NetworkCapabilities.NET_CAPABILITY_INTERNET)) {
                                isWifi = true
                                break
                            }
                        }
                    }
                    result.success(isWifi)
                }
                "getDeviceModel" -> {
                    // My Profile naam ke sath Firebase mein mobile
                    // model jata hai, masalan "TECNO CK6n".
                    val maker = Build.MANUFACTURER?.trim().orEmpty()
                    val model = Build.MODEL?.trim().orEmpty()
                    result.success(
                        if (model.startsWith(maker, ignoreCase = true) || maker.isEmpty()) {
                            model
                        } else {
                            "$maker $model"
                        }
                    )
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
                  try {
                    requestNotificationPermissionIfNeeded()
                    DownloadForegroundService.start(
                        this,
                        call.argument<String>("title") ?: "Downloading",
                        call.argument<String>("text")
                            ?: "StreamMax is downloading in the background",
                        call.argument<Int>("progress") ?: -1
                    )
                    result.success(true)
                  } catch (e: Exception) {
                    result.error("FGS_START_FAILED", e.message, null)
                  }
                }
                "update" -> {
                  try {
                    DownloadForegroundService.update(
                        this,
                        call.argument<String>("title") ?: "Downloading",
                        call.argument<String>("text")
                            ?: "StreamMax is downloading in the background",
                        call.argument<Int>("progress") ?: -1
                    )
                    result.success(true)
                  } catch (e: Exception) {
                    result.error("FGS_UPDATE_FAILED", e.message, null)
                  }
                }
                "stop" -> {
                    DownloadForegroundService.stop(this)
                    result.success(true)
                }
                "isBatteryExempt" -> {
                    try {
                        val pm = getSystemService(Context.POWER_SERVICE)
                            as android.os.PowerManager
                        result.success(
                            Build.VERSION.SDK_INT <
                                Build.VERSION_CODES.M ||
                                pm.isIgnoringBatteryOptimizations(packageName)
                        )
                    } catch (e: Exception) {
                        result.success(false)
                    }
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
                            // Only claim success when the receiver
                            // actually accepts the media load.
                            loadCastMedia(session, media) { ok ->
                                result.success(if (ok) "playing" else "error:load_failed")
                            }
                        } else {
                            // Never overwrite a still-pending cast:
                            // its Dart future would hang forever
                            // (finding 53).
                            completePendingCast("error:cancelled")
                            pendingCast = media
                            pendingCastResult = result
                            ensureCastListener(castContext)
                            showCastPicker()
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
        pushChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.waiz.streammax/push")
        pushChannel?.setMethodCallHandler { call, result ->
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
                        val data = call.argument<Map<String, String>>("data")
                        data?.forEach { (k, v) -> putExtra("push_$k", v) }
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

    // Completes the pending cast call exactly once (finding 53).
    // Every exit path -- picker dismissed, session failed/ended,
    // a newer cast tap, activity destroyed -- goes through here so
    // the Dart future can never hang.
    private fun completePendingCast(value: String) {
        val result = pendingCastResult
        pendingCast = null
        pendingCastResult = null
        try {
            result?.success(value)
        } catch (e: Exception) {}
    }

    private fun ensureCastListener(castContext: CastContext) {
        if (castListener != null) return
        val listener = object : SessionManagerListener<CastSession> {
            override fun onSessionStarted(session: CastSession, sessionId: String) {
                val media = pendingCast
                val result = pendingCastResult
                pendingCast = null
                pendingCastResult = null
                if (media != null) {
                    loadCastMedia(session, media) { ok ->
                        result?.success(if (ok) "playing" else "error:load_failed")
                    }
                }
            }
            override fun onSessionResumed(session: CastSession, wasSuspended: Boolean) {
                val media = pendingCast
                val result = pendingCastResult
                pendingCast = null
                pendingCastResult = null
                if (media != null) {
                    loadCastMedia(session, media) { ok ->
                        result?.success(if (ok) "playing" else "error:load_failed")
                    }
                }
            }
            override fun onSessionStarting(session: CastSession) {}
            override fun onSessionStartFailed(session: CastSession, error: Int) {
                completePendingCast("error:session_failed")
            }
            override fun onSessionEnding(session: CastSession) {}
            override fun onSessionEnded(session: CastSession, error: Int) {
                // Only completes a still-pending cast; after a
                // normal cast this is a no-op (pending is null).
                if (pendingCastResult != null) {
                    completePendingCast("error:cancelled")
                }
            }
            override fun onSessionResuming(session: CastSession, sessionId: String) {}
            override fun onSessionResumeFailed(session: CastSession, error: Int) {
                if (pendingCastResult != null) {
                    completePendingCast("error:session_failed")
                }
            }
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
        val dialog = CastPickerDialogFragment()
        dialog.routeSelector = selector
        dialog.onDismissed = {
            // The picker also dismisses when a route IS chosen, so
            // do not cancel immediately: give the session a moment
            // to start, then cancel only if this same cast is
            // still pending with no session at all (user backed
            // out of the picker, finding 53).
            val pendingAtDismiss = pendingCastResult
            if (pendingAtDismiss != null) {
                Handler(Looper.getMainLooper()).postDelayed({
                    try {
                        val session = CastContext.getSharedInstance(this)
                            .sessionManager.currentCastSession
                        if (pendingCastResult === pendingAtDismiss &&
                            session == null
                        ) {
                            completePendingCast("error:cancelled")
                        }
                    } catch (e: Exception) {
                        if (pendingCastResult === pendingAtDismiss) {
                            completePendingCast("error:cancelled")
                        }
                    }
                }, 1500)
            }
        }
        dialog.show(supportFragmentManager, "cast_picker")
    }

    private fun loadCastMedia(
        session: CastSession,
        media: Map<String, Any?>,
        onResult: (Boolean) -> Unit
    ) {
        val url = media["url"] as? String ?: run {
            onResult(false)
            return
        }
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
        val client = session.remoteMediaClient
        if (client == null) {
            onResult(false)
            return
        }
        client.load(request).setResultCallback { result ->
            onResult(result.status.isSuccess)
        }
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
        // Do not leave our session listener (holding this activity)
        // registered in CastContext, and never leave a cast call
        // pending (finding 53).
        castListener?.let { listener ->
            try {
                CastContext.getSharedInstance(this).sessionManager
                    .removeSessionManagerListener(listener, CastSession::class.java)
            } catch (e: Exception) {}
            castListener = null
        }
        completePendingCast("error:cancelled")
        volumeReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (e: Exception) {}
            volumeReceiver = null
        }
        super.onDestroy()
    }
}

// Cast device picker that reports dismissal, so backing out of
// the picker completes the pending cast call instead of leaving
// the Dart future hanging (finding 53).
class CastPickerDialogFragment : MediaRouteChooserDialogFragment() {
    var onDismissed: (() -> Unit)? = null

    override fun onDismiss(dialog: DialogInterface) {
        super.onDismiss(dialog)
        onDismissed?.invoke()
    }
}
