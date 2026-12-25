package com.waiz.streammax.tv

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

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "streammax_tv/remote")
        channel?.setMethodCallHandler { call, result ->
            if (call.method == "deviceName") {
                result.success("${Build.MANUFACTURER} ${Build.MODEL}")
            } else if (call.method == "playerActive") {
                playerActive = call.arguments as? Boolean ?: false
                result.success(true)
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
            if (cmd != null && cmd != "toggle" && cmd != "pause" && cmd != "play") {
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
