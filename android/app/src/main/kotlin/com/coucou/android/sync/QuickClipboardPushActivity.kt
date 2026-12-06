package com.coucou.android.sync

import android.app.Activity
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.widget.Toast
import com.coucou.android.app.CoucouApp

/**
 * Translucent, non-exported foreground activity launched by the Quick Settings "Send Copy to Mac"
 * tile. Obtaining brief window focus lets Android 10+ grant legitimate clipboard access without
 * opening Coucou's full UI, then immediately finishes back to the user's current app.
 */
class QuickClipboardPushActivity : Activity() {
    private var handled = false
    private val main = Handler(Looper.getMainLooper())
    private val timeout = Runnable {
        if (!handled) {
            handled = true
            finishSilently()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        main.postDelayed(timeout, 900L)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus || handled) return
        handled = true
        main.removeCallbacks(timeout)
        val app = application as? CoucouApp
        val ok = app?.model?.syncHub?.pushCurrentClipboardToMac() == true
        val msg = if (ok) "Sent clipboard to Mac Copies ✓" else "Clipboard empty, sensitive, or Mac offline"
        Toast.makeText(this, msg, Toast.LENGTH_SHORT).show()
        finishSilently()
    }

    override fun onDestroy() {
        main.removeCallbacks(timeout)
        super.onDestroy()
    }

    private fun finishSilently() {
        finish()
        @Suppress("DEPRECATION")
        overridePendingTransition(0, 0)
    }
}
