package com.nogringo.iolite

import android.app.Notification
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
import android.net.ConnectivityManager
import android.net.Network
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationChannelCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Keeps iolite running once it is closed, for it to stay connected to the
 * message relays where no app receives pushes.
 *
 * The Android side of lib/src/push/background_run.dart. Call it on the main
 * thread.
 */
class ConnectionService : Service() {
    private val main = Handler(Looper.getMainLooper())

    private val networks = object : ConnectivityManager.NetworkCallback() {
        // also called for the one that is there when the service starts
        override fun onAvailable(network: Network) {
            main.post { channel?.invokeMethod("network", null) }
        }
    }

    override fun onBind(intent: Intent?) = null

    override fun onCreate() {
        super.onCreate()
        getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(networks)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        isStarting = false
        try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification(), FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } catch (e: IllegalStateException) {
            Log.w(TAG, "The connection does not stay in front", e)
            stopSelf()
            return START_NOT_STICKY
        }
        isRunning = isWanted(this)
        // after a reboot, nothing else starts it. It takes longer than Android
        // gives to come to the front
        if (isRunning) IoliteEngine.get(this) else stopSelf()
        return START_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(networks)
        super.onDestroy()
    }

    private fun notification(): Notification {
        val texts = preferences(this)
        NotificationManagerCompat.from(this).createNotificationChannel(
            NotificationChannelCompat.Builder(CHANNEL, NotificationManagerCompat.IMPORTANCE_LOW)
                .setName(texts.getString(CHANNEL_NAME, null) ?: "iolite")
                .setShowBadge(false)
                .build(),
        )
        val open = packageManager.getLaunchIntentForPackage(packageName)
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(texts.getString(TITLE, null) ?: "iolite")
            .setContentIntent(PendingIntent.getActivity(this, 0, open, PendingIntent.FLAG_IMMUTABLE))
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setOngoing(true)
            .build()
    }

    companion object {
        private const val TAG = "iolite"
        private const val CHANNEL = "connection"

        /** [SystemCalls] has 1 and 2. */
        private const val NOTIFICATION_ID = 3
        private const val TITLE = "title"
        private const val CHANNEL_NAME = "channelName"
        private const val AWAKE_AT_MOST = 60_000L

        private var channel: MethodChannel? = null
        private var awake: PowerManager.WakeLock? = null
        private var isStarting = false
        private var isRunning = false

        fun attach(messenger: BinaryMessenger, context: Context) {
            channel = MethodChannel(messenger, "iolite/connection").also {
                it.setMethodCallHandler { call, result ->
                    when (call.method) {
                        "keep" -> keep(context, call)
                        "stop" -> stop(context)
                        "wake" -> wake(context)
                        "rest" -> rest()
                        else -> return@setMethodCallHandler result.notImplemented()
                    }
                    result.success(null)
                }
            }
        }

        // The texts are kept for the next start, which comes before Dart
        private fun preferences(context: Context) =
            context.getSharedPreferences("connection", Context.MODE_PRIVATE)

        private fun isWanted(context: Context) = preferences(context).contains(TITLE)

        private fun keep(context: Context, call: MethodCall) {
            val title = call.argument<String>(TITLE)
            val saved = preferences(context)
            val isSame = saved.getString(TITLE, null) == title
            saved.edit()
                .putString(TITLE, title)
                .putString(CHANNEL_NAME, call.argument<String>(CHANNEL_NAME))
                .apply()
            if (!isSame || !isRunning) start(context)
        }

        private fun stop(context: Context) {
            preferences(context).edit().clear().apply()
            // Android crashes an app that stops a service before it came to the
            // front: one that is starting stops by itself
            if (!isRunning) return
            // not in onDestroy, which comes after a start that follows at once
            isRunning = false
            context.stopService(Intent(context, ConnectionService::class.java))
        }

        fun start(context: Context) {
            if (isStarting || !isWanted(context)) return
            try {
                ContextCompat.startForegroundService(context, Intent(context, ConnectionService::class.java))
                isStarting = true
            } catch (e: IllegalStateException) {
                // iolite is not before the eyes of the user: it asks again once it is
                Log.w(TAG, "The connection does not start", e)
            }
        }

        private fun wake(context: Context) {
            rest()
            awake = context.getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "iolite:message")
                .also { it.acquire(AWAKE_AT_MOST) }
        }

        private fun rest() {
            awake?.run { if (isHeld) release() }
            awake = null
        }
    }
}

/** Starts [ConnectionService] again after a reboot or an update of iolite. */
class RestartReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = ConnectionService.start(context)
}
