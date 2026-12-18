package com.oneinsure.lock

import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    // True while the camera, a permission prompt or an import needs Pinora to
    // stay alive in the background (set from Dart).
    private var allowBackground = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Block screenshots, screen recording and the recent-apps preview.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pinora/app").setMethodCallHandler { call, result ->
            when (call.method) {
                // Close the app and take it out of the recent-apps list.
                "setAllowBackground" -> {
                    allowBackground = call.arguments as Boolean
                    result.success(null)
                }
                "closeApp" -> {
                    result.success(null)
                    finishAndRemoveTask()
                }
                else -> result.notImplemented()
            }
        }
    }

    // Leaving Pinora any way (Home, recent apps, another app, screen off)
    // closes it at once, so it never shows in recent apps.
    override fun onPause() {
        super.onPause()
        if (!allowBackground && !isChangingConfigurations) finishAndRemoveTask()
    }
}
