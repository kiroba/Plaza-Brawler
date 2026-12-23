package com.omniverse.plazabrawler

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Phone-to-phone app sharing (Plan A QR + B1 Quick Share): Dart needs
        // this app's own installed APK path, which no plugin exposes.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getApkPath" -> result.success(applicationInfo.sourceDir)
                    "getVersionName" -> result.success(
                        packageManager.getPackageInfo(packageName, 0).versionName
                    )
                    else -> result.notImplemented()
                }
            }
    }

    companion object {
        private const val CHANNEL = "com.omniverse.plazabrawler/share_app"
    }
}
