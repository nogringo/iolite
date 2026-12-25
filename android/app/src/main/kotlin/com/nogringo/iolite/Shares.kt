package com.nogringo.iolite

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import androidx.core.content.IntentCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.util.concurrent.Executors

/**
 * What another app shares with iolite. Any app can send such an intent, and
 * name in it a file that iolite alone may read: see [isForeign].
 *
 * The Android side of lib/src/shares.dart.
 */
object Shares {
    private val main = Handler(Looper.getMainLooper())

    // the app that shares may take its time to answer
    private val background = Executors.newCachedThreadPool()
    private var shared: Intent? = null

    private class OverLimitException : IOException()

    fun attach(messenger: BinaryMessenger, context: Context) {
        MethodChannel(messenger, "iolite/shares").setMethodCallHandler { call, result ->
            when (call.method) {
                "take" -> {
                    val intent = shared
                    shared = null
                    answer(result) { intent?.let { contentOf(it, context) } }
                }
                "copy" -> answer(result) {
                    copy(
                        Uri.parse(call.argument<String>("uri")!!),
                        File(call.argument<String>("path")!!),
                        call.argument<Number>("maxBytes")!!.toLong(),
                        context,
                    )
                    null
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Keeps what [intent] shares, if it does, until iolite takes it. */
    fun hold(intent: Intent) {
        if (intent.action != Intent.ACTION_SEND && intent.action != Intent.ACTION_SEND_MULTIPLE) return
        // the recent apps give again the intent iolite was opened with
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        shared = intent
    }

    private fun answer(result: MethodChannel.Result, work: () -> Any?) = background.execute {
        try {
            val answer = work()
            main.post { result.success(answer) }
        } catch (e: Exception) {
            val code = if (e is OverLimitException) "over limit" else "unread"
            main.post { result.error(code, e.toString(), null) }
        }
    }

    private fun contentOf(intent: Intent, context: Context): Map<String, Any> {
        val uris = if (intent.action == Intent.ACTION_SEND) {
            listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
        } else {
            IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
        }
        return mapOf(
            "text" to intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString().orEmpty(),
            "files" to uris.map { mapOf("uri" to it.toString(), "name" to nameOf(it, context)) },
        )
    }

    private fun nameOf(uri: Uri, context: Context): String {
        val name = try {
            if (isForeign(uri, context)) displayNameOf(uri, context) else null
        } catch (_: Exception) {
            null
        }
        return name ?: uri.lastPathSegment.orEmpty()
    }

    private fun displayNameOf(uri: Uri, context: Context): String? =
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }

    /** Whether another app gives the file at [uri], and not the disk or iolite itself. */
    private fun isForeign(uri: Uri, context: Context): Boolean {
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) return false
        // the system leaves out the user that may come first, as in 0@authority
        val authority = uri.authority?.substringAfterLast('@') ?: return false
        val iolite = context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_PROVIDERS)
        return iolite.providers.orEmpty().none { authority in it.authority.split(';') }
    }

    private fun copy(uri: Uri, to: File, maxBytes: Long, context: Context) {
        if (!isForeign(uri, context)) throw SecurityException("$uri is not of another app")
        val from = context.contentResolver.openInputStream(uri) ?: throw FileNotFoundException()
        from.use { input ->
            to.outputStream().use { output ->
                val buffer = ByteArray(64 * 1024)
                var left = maxBytes
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    left -= count
                    if (left < 0) throw OverLimitException()
                    output.write(buffer, 0, count)
                }
            }
        }
    }
}
