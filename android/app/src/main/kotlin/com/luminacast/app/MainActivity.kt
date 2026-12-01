package com.luminacast.app

import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val lifecycleChannelName = "com.luminacast/lifecycle"
    private val chromecastChannelName = "com.luminacast/chromecast"
    private var discoveryLock: WifiManager.MulticastLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, lifecycleChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startKeepAlive" -> {
                        val title = call.argument<String>("title") ?: "正在投屏"
                        val intent = Intent(this, CastForegroundService::class.java).apply {
                            putExtra(CastForegroundService.EXTRA_TITLE, title)
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(null)
                    }
                    "stopKeepAlive" -> {
                        stopService(Intent(this, CastForegroundService::class.java))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, chromecastChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "discover" -> {
                        acquireDiscoveryMulticastLock()
                        // Google Cast SDK integration hook: attach CastContext / MediaRouter discovery here.
                        result.success(emptyList<Map<String, Any>>())
                    }
                    "loadMedia" -> {
                        result.error(
                            "CAST_SDK_NOT_LINKED",
                            "请在 android/app/build.gradle 中添加 play-services-cast-framework 依赖以启用 Chromecast",
                            null
                        )
                    }
                    "play", "pause", "stop", "seek", "setVolume" -> result.success(null)
                    else -> result.notImplemented()
                }
            }
    }

    private fun acquireDiscoveryMulticastLock() {
        if (discoveryLock?.isHeld == true) return
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        discoveryLock = wifi.createMulticastLock("lumina_discovery").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    override fun onDestroy() {
        if (discoveryLock?.isHeld == true) {
            discoveryLock?.release()
        }
        super.onDestroy()
    }
}
