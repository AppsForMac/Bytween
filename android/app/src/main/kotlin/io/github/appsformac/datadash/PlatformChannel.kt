package io.github.appsformac.datadash

import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.StatFs
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * "datadash/platform": device facts the Dart side needs at start-up.
 *
 * - isTv: true on Android TV, Google TV and Fire TV (Fire OS reports the
 *   television UI mode and/or the leanback feature; no Play services needed).
 * - freeBytes: free space in the cache directory.
 * - deviceName: the name set in Android settings, else the model.
 */
object PlatformChannel {
    const val NAME = "datadash/platform"
    const val STORAGE = "datadash/storage"

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "isTv" -> result.success(isTv(app))
                "freeBytes" -> try {
                    val stat = StatFs(app.cacheDir.absolutePath)
                    result.success(stat.availableBytes)
                } catch (e: IllegalArgumentException) {
                    result.error("statfs", e.message, null)
                }
                "cacheDir" -> result.success(app.cacheDir.absolutePath)
                "deviceName" -> result.success(deviceName(app))
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, STORAGE).setMethodCallHandler { call, result ->
            when (call.method) {
                "freeBytes" -> try {
                    val requested = call.argument<String>("path")
                    var dir = java.io.File(requested ?: app.cacheDir.absolutePath)
                    while (!dir.exists() && dir.parentFile != null) dir = dir.parentFile!!
                    val stat = StatFs(dir.absolutePath)
                    result.success(mapOf("free" to stat.availableBytes, "total" to stat.totalBytes))
                } catch (e: IllegalArgumentException) {
                    result.error("statfs", e.message, null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun deviceName(context: Context): String {
        val set = try {
            Settings.Global.getString(context.contentResolver, "device_name")
        } catch (e: SecurityException) {
            null
        }
        if (!set.isNullOrBlank()) return set
        return Build.MODEL ?: "Android TV"
    }

    fun isTv(context: Context): Boolean {
        val ui = context.getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        if (ui?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION) return true
        val pm = context.packageManager
        @Suppress("DEPRECATION")
        return pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
            pm.hasSystemFeature(PackageManager.FEATURE_TELEVISION) ||
            pm.hasSystemFeature("amazon.hardware.fire_tv")
    }
}
