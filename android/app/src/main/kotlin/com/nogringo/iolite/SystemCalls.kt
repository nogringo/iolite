package com.nogringo.iolite

import android.annotation.SuppressLint
import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.Person
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/** The Android side of lib/src/calls/system_calls.dart. */
@SuppressLint("StaticFieldLeak") // the context of the application
object SystemCalls : MethodChannel.MethodCallHandler {
    const val ANSWER = "com.nogringo.iolite.ANSWER_CALL"
    const val HANG_UP = "com.nogringo.iolite.HANG_UP_CALL"

    /** What the Dart side wants back with an action on a call. */
    const val CALL = "call"
    const val ONGOING_ID = 2
    private const val RINGING_ID = 1
    private const val RINGING = "calls"
    private const val ONGOING = "ongoing-call"
    private const val TAG = "iolite"

    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private var activity = WeakReference<MainActivity>(null)
    private var darkAtEar: PowerManager.WakeLock? = null

    /** Whether iolite may show over the lock screen: it shows the call, and nothing else. */
    var isGoingOn = false
        private set(value) {
            field = value
            activity.get()?.followCall()
        }

    /** Next to the cheek, the screen turns off. Otherwise it stays on. */
    var isAtEar = false
        private set

    /** What [CallService] shows. */
    var ongoing: Notification? = null
        private set
    var hasCamera = false
        private set

    fun attach(messenger: BinaryMessenger, context: Context) {
        this.context = context
        channel = MethodChannel(messenger, "iolite/calls").also { it.setMethodCallHandler(this) }
    }

    fun showsIn(activity: MainActivity) {
        this.activity = WeakReference(activity)
    }

    /** Tells the app what the user did with a call in a notification. */
    fun tell(method: String, note: String, whenDone: () -> Unit = {}) {
        channel.invokeMethod(method, note, object : MethodChannel.Result {
            override fun success(result: Any?) = whenDone()
            override fun error(code: String, message: String?, details: Any?) = whenDone()
            override fun notImplemented() = whenDone()
        })
    }

    fun stopRinging() = notifications.cancel(RINGING_ID)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "ring" -> ring(call)
            "settle" -> stopRinging()
            "ringing" -> return result.success(ringing())
            "hold" -> hold(call)
            "clear" -> clear()
            "unlock" -> return unlock(result)
            else -> return result.notImplemented()
        }
        result.success(null)
    }

    private val notifications
        get() = context.getSystemService(NotificationManager::class.java)

    private fun ringing(): String? = notifications.activeNotifications
        .find { it.id == RINGING_ID }?.notification?.extras?.getString(CALL)

    private fun ring(call: MethodCall) {
        isAtEar = false
        isGoingOn = true
        createChannel(RINGING, call.argument<String>("channelName")!!, rings = true)
        val note = call.argument<String>("note")!!
        val notification = builder(RINGING, call)
            .addExtras(Bundle().apply { putString(CALL, note) })
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setTimeoutAfter(call.argument<Number>("lasts")!!.toLong())
            .setFullScreenIntent(open(null, note), true)
            .setStyle(
                NotificationCompat.CallStyle
                    .forIncomingCall(caller(call), hangUp(note), open(ANSWER, note))
                    .setIsVideo(call.argument<Boolean>("isVideo")!!)
            )
            .build()
        notification.flags = notification.flags or Notification.FLAG_INSISTENT
        notifications.notify(RINGING_ID, notification)
    }

    private fun hold(call: MethodCall) {
        isAtEar = call.argument<Boolean>("atEar")!!
        isGoingOn = true
        // before Android 8, a channel is nothing and the priority speaks
        createChannel(ONGOING, call.argument<String>("channelName")!!, rings = false)
        val connectedAt = call.argument<Number>("connectedAt")?.toLong()
        hasCamera = call.argument<Boolean>("hasCamera")!!
        ongoing = builder(ONGOING, call)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setUsesChronometer(connectedAt != null)
            .setShowWhen(connectedAt != null)
            .setWhen(connectedAt ?: 0)
            .setStyle(NotificationCompat.CallStyle.forOngoingCall(caller(call), hangUp(call.argument<String>("note")!!)))
            .build()
        stopRinging()
        goDarkAtEar(isAtEar)
        try {
            ContextCompat.startForegroundService(context, Intent(context, CallService::class.java))
        } catch (e: IllegalStateException) {
            // the user left meanwhile: the call goes on for as long as Android lets it
            Log.w(TAG, "The call has no service", e)
        }
    }

    private fun clear() {
        isGoingOn = false
        ongoing = null
        goDarkAtEar(false)
        stopRinging()
        context.stopService(Intent(context, CallService::class.java))
    }

    private fun unlock(result: MethodChannel.Result) {
        val keyguard = context.getSystemService(KeyguardManager::class.java)
        val shown = activity.get()
        if (!keyguard.isKeyguardLocked) return result.success(true)
        if (shown == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return result.success(false)
        keyguard.requestDismissKeyguard(shown, object : KeyguardManager.KeyguardDismissCallback() {
            override fun onDismissSucceeded() = result.success(true)
            override fun onDismissCancelled() = result.success(false)
            override fun onDismissError() = result.success(false)
        })
    }

    @SuppressLint("WakelockTimeout") // released at the end of the call
    private fun goDarkAtEar(goes: Boolean) {
        darkAtEar?.release()
        darkAtEar = null
        val power = context.getSystemService(PowerManager::class.java)
        val level = PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK
        if (!goes || !power.isWakeLockLevelSupported(level)) return
        darkAtEar = power.newWakeLock(level, "iolite:call").also { it.acquire() }
    }

    private fun caller(call: MethodCall) =
        Person.Builder().setName(call.argument<String>("name")).setImportant(true).build()

    private fun builder(channel: String, call: MethodCall) =
        NotificationCompat.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(call.argument<String>("name"))
            .setContentText(call.argument<String>("text"))
            .setSubText(call.argument<String>("identity"))
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setContentIntent(open(null, call.argument<String>("note")!!))
            .setOngoing(true)

    /** Opens iolite, and answers the call with [ANSWER]. */
    private fun open(action: String?, note: String): PendingIntent {
        val intent = Intent(context, MainActivity::class.java)
            .setAction(action)
            .putExtra(CALL, note)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        return PendingIntent.getActivity(context, 0, intent, FLAGS)
    }

    private fun hangUp(note: String): PendingIntent {
        val intent = Intent(context, HangUpReceiver::class.java).setAction(HANG_UP).putExtra(CALL, note)
        return PendingIntent.getBroadcast(context, 0, intent, FLAGS)
    }

    private const val FLAGS = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE

    private fun createChannel(id: String, name: String, rings: Boolean) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val importance =
            if (rings) NotificationManager.IMPORTANCE_HIGH else NotificationManager.IMPORTANCE_LOW
        val channel = NotificationChannel(id, name, importance)
        if (rings) {
            channel.setSound(
                RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE),
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build(),
            )
            channel.enableVibration(true)
            channel.vibrationPattern = longArrayOf(0, 1000, 1000)
        }
        notifications.createNotificationChannel(channel)
    }
}

/** Declines or ends a call from its notification, without opening iolite. */
class HangUpReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val note = intent.getStringExtra(SystemCalls.CALL) ?: return
        IoliteEngine.get(context)
        SystemCalls.stopRinging()
        // the other has to hear of it before Android stops the process
        val pending = goAsync()
        SystemCalls.tell("hangUp", note) { pending.finish() }
    }
}
