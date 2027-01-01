package com.waiz.streammax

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
import androidx.core.app.NotificationCompat

/**
 * Foreground service that keeps the app process alive while the existing
 * Dart DownloadService is downloading, so downloads continue when the app
 * is minimized or the screen is off (as far as Android allows). It does
 * NOT download anything itself and does not change any
 * server/download-source logic.
 *
 * Note: force-stopping the app from Android Settings still kills the
 * process and any in-flight download — no foreground service can prevent
 * that. Swiping the task away may also detach the Flutter engine on some
 * OEM builds. Partial files are handled by DownloadService's existing
 * pause/resume storage on next launch.
 */
class DownloadForegroundService : Service() {

    companion object {
        const val ACTION_START = "com.waiz.streammax.action.DOWNLOAD_START"
        const val ACTION_UPDATE = "com.waiz.streammax.action.DOWNLOAD_UPDATE"
        const val ACTION_STOP = "com.waiz.streammax.action.DOWNLOAD_STOP"
        const val EXTRA_TITLE = "extra_title"
        const val EXTRA_TEXT = "extra_text"
        const val EXTRA_PROGRESS = "extra_progress" // 0..100, -1 = indeterminate

        // v2: IMPORTANCE_LOW put the notification in the "Silent"
        // section, where Android/Tecno greys out the header icon
        // (black circle). Default importance keeps the icon colored;
        // sound/vibration are disabled below so it stays quiet.
        private const val CHANNEL_ID = "streammax_downloads_v2"
        private const val NOTIFICATION_ID = 4711

        @Volatile
        var isRunning: Boolean = false
            private set

        // Last notification shown, so onTaskRemoved can re-post it if
        // the user swipes the app away mid-download.
        @Volatile
        var lastTitle: String = "Downloading"
        @Volatile
        var lastText: String = "StreamMax is downloading in the background"
        @Volatile
        var lastProgress: Int = -1

        fun start(context: Context, title: String, text: String, progress: Int) {
            val intent = Intent(context, DownloadForegroundService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_TEXT, text)
                putExtra(EXTRA_PROGRESS, progress)
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: Exception) {
                // Finding 141: background FGS start can be refused;
                // never crash the app for a notification service.
                isRunning = false
                throw e
            }
        }

        fun update(context: Context, title: String, text: String, progress: Int) {
            if (!isRunning) {
                start(context, title, text, progress)
                return
            }
            val intent = Intent(context, DownloadForegroundService::class.java).apply {
                action = ACTION_UPDATE
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_TEXT, text)
                putExtra(EXTRA_PROGRESS, progress)
            }
            try {
                context.startService(intent)
            } catch (e: Exception) {
                isRunning = false
                throw e
            }
        }

        fun stop(context: Context) {
            val intent = Intent(context, DownloadForegroundService::class.java).apply {
                action = ACTION_STOP
            }
            try {
                context.startService(intent)
            } catch (e: Exception) {
                try {
                    context.stopService(
                        Intent(context, DownloadForegroundService::class.java)
                    )
                } catch (_: Exception) {
                }
            }
        }
    }

    // Finding 94: the foreground service keeps the process alive
    // but not the CPU. Without a partial wake lock the CPU can
    // suspend when the screen turns off and the Dart download loop
    // stalls, even though WAKE_LOCK was already declared.
    private var wakeLock: PowerManager.WakeLock? = null

    private fun acquireWakeLock() {
        try {
            if (wakeLock?.isHeld == true) return
            val powerManager =
                getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = powerManager.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "StreamMax:DownloadWakeLock"
            ).apply {
                setReferenceCounted(false)
                // 6-hour cap matches the dataSync FGS budget; a
                // forgotten lock can never drain the battery forever.
                acquire(6 * 60 * 60 * 1000L)
            }
        } catch (_: Exception) {
            // Download still runs via the foreground service.
        }
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {
        }
        wakeLock = null
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent != null && intent.action != ACTION_STOP) {
            lastTitle = intent.getStringExtra(EXTRA_TITLE) ?: lastTitle
            lastText = intent.getStringExtra(EXTRA_TEXT) ?: lastText
            lastProgress = intent.getIntExtra(EXTRA_PROGRESS, lastProgress)
        }
        when (intent?.action) {
            ACTION_STOP -> {
                isRunning = false
                releaseWakeLock()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_START, ACTION_UPDATE -> {
                val notification = buildNotification(intent)
                if (isRunning && intent?.action == ACTION_UPDATE) {
                    val manager =
                        getSystemService(Context.NOTIFICATION_SERVICE)
                                as NotificationManager
                    manager.notify(NOTIFICATION_ID, notification)
                } else {
                    // ACTION_START, or an UPDATE that reached a fresh
                    // service instance (isRunning reset): promote to
                    // foreground instead of posting an ongoing
                    // notification from a killable background service.
                    startForegroundCompat(notification)
                }
                isRunning = true
                acquireWakeLock()
            }
            else -> {
                // Finding 86: a null intent is a system restart after
                // the process was killed (old START_STICKY builds), and
                // an unknown action is not a download. The Dart engine
                // is not restarted with us, so no download resumes:
                // posting the default "Downloading" foreground
                // notification would leave a zombie in the shade.
                // Stop cleanly instead; DownloadService resumes
                // interrupted downloads on next app launch.
                isRunning = false
                releaseWakeLock()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
        }
        // Finding 86: NOT_STICKY. If the system kills the process
        // under memory pressure, restarting this service alone does
        // not restart Dart or the download; it only resurrects the
        // notification. Resume is Dart's job on next launch.
        return START_NOT_STICKY
    }

    /**
     * Finding 86: Android 15+ caps dataSync foreground services
     * (about 6 hours per 24 hours) and calls this when the budget
     * runs out. Stop cleanly inside the grace period; ignoring it
     * lets the system kill the app with a timeout exception. The
     * partial download stays on disk and Dart resumes it on next
     * launch / user retry. Only invoked on API 35+; compileSdk 36.
     */
    override fun onTimeout(startId: Int, fgsType: Int) {
        isRunning = false
        releaseWakeLock()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun startForegroundCompat(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // User swiped the app away from Recents mid-download. On many
        // OEM builds this only removes the task; re-asserting the
        // foreground service keeps the process + notification alive so
        // the Dart download keeps running. If the OEM kills the whole
        // process anyway (Tecno/HiOS often does), DownloadService
        // auto-resumes the interrupted download on next launch.
        if (isRunning) {
            try {
                start(this, lastTitle, lastText, lastProgress)
            } catch (_: Exception) {
            }
        }
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        isRunning = false
        releaseWakeLock()
        super.onDestroy()
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager =
            getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Downloads",
            NotificationManager.IMPORTANCE_DEFAULT
        ).apply {
            description = "Shows progress while StreamMax downloads in the background"
            setShowBadge(false)
            setSound(null, null)
            enableVibration(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(intent: Intent?): Notification {
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "Downloading"
        val text = intent?.getStringExtra(EXTRA_TEXT)
            ?: "StreamMax is downloading in the background"
        val progress = intent?.getIntExtra(EXTRA_PROGRESS, -1) ?: -1

        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val contentIntent = PendingIntent.getActivity(
            this, 0, openIntent, pendingFlags
        )

        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(title)
            .setContentText(text)
            // Small exact-size S icon (white mark, transparent
            // background); Android puts it in a red circle via
            // setColor, like LinkedIn's "in" on blue.
            .setSmallIcon(R.drawable.ic_stat_streammax)
            .setColor(0xFFD81E26.toInt())
            .setColorized(true)
            .setLargeIcon(
                android.graphics.BitmapFactory.decodeResource(
                    resources, R.mipmap.ic_launcher
                )
            )
            .setContentIntent(contentIntent)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setSilent(true)

        if (progress in 0..100) {
            builder.setProgress(100, progress, false)
        } else {
            builder.setProgress(0, 0, true)
        }
        return builder.build()
    }

}
