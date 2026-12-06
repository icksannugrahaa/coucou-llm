package com.coucou.android.app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.widget.Toast
import com.coucou.android.MainActivity
import com.coucou.android.R
import com.coucou.android.core.ShareDraft

/**
 * "Share to Coucou":
 * - Files / images (ACTION_SEND / ACTION_SEND_MULTIPLE with EXTRA_STREAM) are sent directly to Mac Files & Shelf over LAN.
 * - Plain text (text/plain) still opens the Chat box with the cleaned draft as before.
 */
class ShareActivity : Activity() {
    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(AppLanguage.wrap(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val model = (application as CoucouApp).model
        val shared = intent

        val uris = extractUris(shared)
        if (uris.isNotEmpty()) {
            if (model.mode != Mode.PAIRED) {
                Toast.makeText(this, R.string.share_not_paired, Toast.LENGTH_LONG).show()
            } else {
                for (uri in uris) {
                    model.syncHub.sendUriToMac(uri)
                }
                Toast.makeText(this, "Sending ${uris.size} file(s) to Mac Files & Shelf…", Toast.LENGTH_SHORT).show()
            }
            finish()
            return
        }

        val text = if (shared?.action == Intent.ACTION_SEND && shared.type?.startsWith("text/plain") == true) {
            runCatching { shared.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString() }.getOrNull()
        } else {
            null
        }
        val clean = ShareDraft.clean(text)
        when (ShareDraft.decide(clean != null, model.chatTabState)) {
            ShareDraft.Outcome.KEEP_AND_OPEN_CHAT -> {
                model.offerShare(clean)
                startActivity(
                    Intent(this, MainActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
                )
            }
            ShareDraft.Outcome.NOT_PAIRED -> Toast.makeText(this, R.string.share_not_paired, Toast.LENGTH_LONG).show()
            ShareDraft.Outcome.CHAT_UNAVAILABLE -> Toast.makeText(this, R.string.share_chat_off, Toast.LENGTH_LONG).show()
            ShareDraft.Outcome.NOTHING_TO_SHARE -> {}
        }
        finish()
    }

    private fun extractUris(intent: Intent?): List<Uri> {
        intent ?: return emptyList()
        return when (intent.action) {
            Intent.ACTION_SEND -> {
                val uri: Uri? = if (Build.VERSION.SDK_INT >= 33) {
                    runCatching { intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java) }.getOrNull()
                } else {
                    @Suppress("DEPRECATION")
                    runCatching { intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM) }.getOrNull()
                }
                listOfNotNull(uri)
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                val list: ArrayList<Uri>? = if (Build.VERSION.SDK_INT >= 33) {
                    runCatching { intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java) }.getOrNull()
                } else {
                    @Suppress("DEPRECATION")
                    runCatching { intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM) }.getOrNull()
                }
                list.orEmpty()
            }
            else -> emptyList()
        }
    }
}
