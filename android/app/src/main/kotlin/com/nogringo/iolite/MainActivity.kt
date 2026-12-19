package com.nogringo.iolite

import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.view.ViewGroup.LayoutParams
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.WindowManager.LayoutParams.FLAG_SECURE
import io.flutter.embedding.android.FlutterActivity

/**
 * Keeps the messages out of the recent apps, which show a picture of the
 * window, or the window itself when they open from the app. A cover hides the
 * window, but may be drawn too late for the picture.
 */
class MainActivity : FlutterActivity() {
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
    }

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
