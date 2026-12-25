package com.nogringo.iolite

import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.view.ViewGroup.LayoutParams
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
import android.view.WindowManager.LayoutParams.FLAG_SECURE
import android.view.WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED
import android.view.WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON

/**
 * Keeps the messages out of the recent apps, which show a picture of the
 * window, or the window itself when they open from the app. A cover hides the
 * window, but may be drawn too late for the picture.
 */
class MainActivity : SharedEngineActivity() {
    private var cover: View? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(false)
        }
        // the app draws behind the buttons: no veil over it
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
        }
        SystemCalls.showsIn(this)
        followCall()
        answerCall(intent)
        // an activity made again gets the same intent
        if (savedInstanceState == null) Shares.hold(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        answerCall(intent)
        Shares.hold(intent)
    }

    private fun answerCall(intent: Intent) {
        if (intent.action != SystemCalls.ANSWER) return
        val note = intent.getStringExtra(SystemCalls.CALL) ?: return
        // an activity made again gets the same intent
        intent.action = null
        SystemCalls.stopRinging()
        SystemCalls.tell("answer", note)
    }

    /** Shows a call over the lock screen, and nothing else. */
    fun followCall() {
        val isGoingOn = SystemCalls.isGoingOn
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(isGoingOn)
            setTurnScreenOn(isGoingOn)
        } else {
            setFlag(FLAG_SHOW_WHEN_LOCKED or FLAG_TURN_SCREEN_ON, isGoingOn)
        }
        setFlag(FLAG_KEEP_SCREEN_ON, isGoingOn && !SystemCalls.isAtEar)
    }

    private fun setFlag(flag: Int, isOn: Boolean) =
        if (isOn) window.addFlags(flag) else window.clearFlags(flag)

    // Since Android 15 the color of the buttons comes from this background, which
    // would stay the one of the theme the app started with.
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        window.setBackgroundDrawable(ColorDrawable(themeBackground()))
    }

    // The recent apps do not pause the app they open from. Since Android 10.
    override fun onTopResumedActivityChanged(isTopResumedActivity: Boolean) {
        super.onTopResumedActivityChanged(isTopResumedActivity)
        if (isTopResumedActivity) uncover() else cover()
    }

    override fun onPause() {
        // Before Android 13 only this flag refuses the picture. Left on, it
        // would also refuse the screenshots the user takes.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            window.addFlags(FLAG_SECURE)
        }
        cover()
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            window.clearFlags(FLAG_SECURE)
        }
        uncover()
    }

    private fun cover() {
        // next to another app, the messages are still being read
        if (cover != null || isInMultiWindowMode) return
        cover = View(this).also {
            it.setBackgroundColor(themeBackground())
            addContentView(it, LayoutParams(MATCH_PARENT, MATCH_PARENT))
        }
    }

    private fun uncover() {
        cover?.let { (it.parent as? ViewGroup)?.removeView(it) }
        cover = null
    }

    private fun themeBackground(): Int {
        val colors = obtainStyledAttributes(intArrayOf(android.R.attr.colorBackground))
        return colors.getColor(0, Color.BLACK).also { colors.recycle() }
    }
}
