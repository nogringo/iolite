package com.nogringo.iolite

import android.content.Context
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Tells which app installed iolite, since a store also updates it.
 *
 * The Android side of lib/src/updates.dart.
 */
object Installer {
    fun attach(messenger: BinaryMessenger, context: Context) {
        MethodChannel(messenger, "iolite/updates").setMethodCallHandler { call, result ->
            if (call.method == "installer") result.success(installer(context)) else result.notImplemented()
        }
    }

    /** Null when the system does not know, as with adb. */
    private fun installer(context: Context): String? {
        val packages = context.packageManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            return packages.getInstallSourceInfo(context.packageName).installingPackageName
        }
        @Suppress("DEPRECATION")
        return packages.getInstallerPackageName(context.packageName)
    }
}
