package com.nogringo.iolite

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor

/**
 * The only Flutter engine of the process, for the activity, [PushService] and
 * [ConnectionService]: two would open the same databases, and a push would go to
 * the one that left.
 *
 * Call it on the main thread.
 */
object IoliteEngine {
    private var engine: FlutterEngine? = null

    fun get(context: Context): FlutterEngine =
        engine ?: create(context.applicationContext).also { engine = it }

    private fun create(context: Context) = FlutterEngine(context).apply {
        // an activity does it, but a push starts the app without one
        localizationPlugin.sendLocalesToFlutter(context.resources.configuration)
        SystemCalls.attach(dartExecutor.binaryMessenger, context)
        CallNetworks.attach(dartExecutor.binaryMessenger, context)
        ConnectionService.attach(dartExecutor.binaryMessenger, context)
        Shares.attach(dartExecutor.binaryMessenger, context)
        Installer.attach(dartExecutor.binaryMessenger, context)
        dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
    }
}
