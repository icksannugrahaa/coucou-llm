package com.coucou.android.sync

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import com.coucou.android.app.CoucouApp

/**
 * Android text-selection action ("Copy to Mac", via ACTION_PROCESS_TEXT).
 * Appears right alongside Copy / Share when selecting text in WhatsApp, Chrome, Notes, etc.
 * Copies the selected text to Android's clipboard AND immediately syncs it to Mac Copies
 * without leaving the current app.
 */
class CopyToMacTextActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val raw = intent?.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()?.trim().orEmpty()
        if (raw.isNotEmpty()) {
            val app = application as? CoucouApp
            val hub = app?.model?.syncHub
            if (hub != null) {
                hub.copyTextFromNotification(raw)
                val sent = hub.pushTextToMac(raw, pinned = false)
                val msg = if (sent) "Copied & sent to Mac ✓" else "Copied (Mac not connected)"
                Toast.makeText(this, msg, Toast.LENGTH_SHORT).show()
            }
        }
        finish()
        @Suppress("DEPRECATION")
        overridePendingTransition(0, 0)
    }
}
