package com.nogringo.iolite

import android.Manifest.permission.CAMERA
import android.Manifest.permission.RECORD_AUDIO
import android.app.Service
import android.content.Intent
import android.content.pm.PackageManager.PERMISSION_GRANTED
import android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
import android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
import android.os.Build
import android.util.Log
import androidx.core.app.ServiceCompat

/** Lets a call keep the microphone and the camera when the user leaves iolite. */
class CallService : Service() {
    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = SystemCalls.ongoing
        if (notification == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            ServiceCompat.startForeground(this, SystemCalls.ONGOING_ID, notification, types())
        } catch (e: RuntimeException) {
            // Android refuses one that starts once the user left
            Log.w("iolite", "The call does not stay in front", e)
            stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun types(): Int {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return 0
        var types = 0
        if (checkSelfPermission(RECORD_AUDIO) == PERMISSION_GRANTED) {
            types = types or FOREGROUND_SERVICE_TYPE_MICROPHONE
        }
        if (SystemCalls.hasCamera && checkSelfPermission(CAMERA) == PERMISSION_GRANTED) {
            types = types or FOREGROUND_SERVICE_TYPE_CAMERA
        }
        return types
    }
}
