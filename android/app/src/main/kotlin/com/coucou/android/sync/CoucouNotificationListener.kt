package com.coucou.android.sync

import android.app.Notification
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import com.coucou.android.app.CoucouApp
import java.util.concurrent.ConcurrentHashMap

/**
 * Mirrors notifications from user-selected Android apps to the paired Mac over LAN,
 * and handles remote Dismiss + Quick Reply (RemoteInput) actions back from Mac.
 */
class CoucouNotificationListener : NotificationListenerService() {
    override fun onListenerConnected() {
        super.onListenerConnected()
        instance = this
    }

    override fun onListenerDisconnected() {
        super.onListenerDisconnected()
        if (instance === this) instance = null
        replyTargets.clear()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        val item = sbn ?: return
        val pkg = item.packageName ?: return
        if (pkg == packageName) return
        val notif = item.notification ?: return
        // Skip group summary shells and silent ongoing foreground service bars
        if ((notif.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return
        if ((notif.flags and Notification.FLAG_ONGOING_EVENT) != 0) return

        val store = (application as? CoucouApp)?.model?.syncHub ?: return
        if (!store.isNotifAppSelected(pkg)) return

        val extras = notif.extras ?: Bundle.EMPTY
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim().orEmpty()
        val text = bigText.ifEmpty { extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim().orEmpty() }
        if (title.isEmpty() && text.isEmpty()) return

        val appLabel = runCatching {
            val ai = packageManager.getApplicationInfo(pkg, 0)
            packageManager.getApplicationLabel(ai).toString()
        }.getOrDefault(pkg)

        val replyAction = findReplyAction(notif)
        if (replyAction != null) {
            replyTargets[item.key] = replyAction
        } else {
            replyTargets.remove(item.key)
        }

        store.sendPhoneNotifToMac(
            id = item.key,
            pkg = pkg,
            app = appLabel,
            title = title,
            text = text,
            ts = item.postTime,
            canReply = replyAction != null,
        )
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        val key = sbn?.key ?: return
        replyTargets.remove(key)
        val store = (application as? CoucouApp)?.model?.syncHub ?: return
        if (store.isNotifAppSelected(sbn.packageName)) {
            store.sendPhoneNotifRemovedToMac(key)
        }
    }

    private fun findReplyAction(notif: Notification): ReplyTarget? {
        val actions = notif.actions ?: return null
        for (action in actions) {
            val inputs = action.remoteInputs ?: continue
            val first = inputs.firstOrNull { it.allowFreeFormInput } ?: continue
            val intent = action.actionIntent ?: continue
            return ReplyTarget(intent, first)
        }
        return null
    }

    private data class ReplyTarget(
        val pendingIntent: android.app.PendingIntent,
        val remoteInput: RemoteInput,
    )

    companion object {
        @Volatile private var instance: CoucouNotificationListener? = null
        private val replyTargets = ConcurrentHashMap<String, ReplyTarget>()

        val isConnected: Boolean get() = instance != null

        fun dismissFromMac(key: String) {
            replyTargets.remove(key)
            runCatching { instance?.cancelNotification(key) }
        }

        fun replyFromMac(context: Context, key: String, replyText: String) {
            val target = replyTargets[key] ?: return
            runCatching {
                val fillIn = Intent()
                val bundle = Bundle().apply { putCharSequence(target.remoteInput.resultKey, replyText) }
                RemoteInput.addResultsToIntent(arrayOf(target.remoteInput), fillIn, bundle)
                target.pendingIntent.send(context, 0, fillIn)
            }
        }
    }
}
