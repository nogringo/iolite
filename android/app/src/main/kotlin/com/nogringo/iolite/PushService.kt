package com.nogringo.iolite

import android.content.Context
import org.unifiedpush.flutter.connector.UnifiedPushService

/** Gives the pushes to the engine of the app, which it starts when needed. */
class PushService : UnifiedPushService() {
    override fun onCreate() {
        // UnifiedPushService only asks for an engine when the process never had one
        getEngine(this)
        super.onCreate()
    }

    override fun getEngine(context: Context) = IoliteEngine.get(context)
}
