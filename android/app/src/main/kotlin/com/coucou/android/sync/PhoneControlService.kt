package com.coucou.android.sync

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import android.os.Build
import android.os.Bundle
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import com.coucou.android.app.CoucouApp
import com.coucou.android.link.ServerMsg

/**
 * Optional AccessibilityService enabling remote touch, swipe, navigation keys, and keyboard typing
 * from the paired Mac while Screen Monitor is active.
 */
class PhoneControlService : AccessibilityService() {
    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        (application as? CoucouApp)?.model?.syncHub?.refreshControlReady()
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        if (instance === this) instance = null
        (application as? CoucouApp)?.model?.syncHub?.refreshControlReady()
        return super.onUnbind(intent)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // Control-only service; does not inspect or log user events.
    }

    override fun onInterrupt() {}

    private fun performRemoteInput(msg: ServerMsg.ScreenInput): Boolean {
        val dm = resources.displayMetrics
        val w = dm.widthPixels.toFloat().coerceAtLeast(1f)
        val h = dm.heightPixels.toFloat().coerceAtLeast(1f)

        return when (msg.kind) {
            "tap" -> {
                val px = (msg.x.toFloat() * w).coerceIn(1f, w - 1f)
                val py = (msg.y.toFloat() * h).coerceIn(1f, h - 1f)
                val path = Path().apply { moveTo(px, py) }
                val gesture = GestureDescription.Builder()
                    .addStroke(GestureDescription.StrokeDescription(path, 0L, 60L))
                    .build()
                dispatchGesture(gesture, null, null)
            }
            "swipe" -> {
                val x1 = (msg.x.toFloat() * w).coerceIn(1f, w - 1f)
                val y1 = (msg.y.toFloat() * h).coerceIn(1f, h - 1f)
                val x2 = (msg.x2.toFloat() * w).coerceIn(1f, w - 1f)
                val y2 = (msg.y2.toFloat() * h).coerceIn(1f, h - 1f)
                val path = Path().apply {
                    moveTo(x1, y1)
                    if (x1 != x2 || y1 != y2) lineTo(x2, y2)
                }
                val gesture = GestureDescription.Builder()
                    .addStroke(GestureDescription.StrokeDescription(path, 0L, msg.durationMs.toLong().coerceIn(50L, 1500L)))
                    .build()
                dispatchGesture(gesture, null, null)
            }
            "key" -> when (msg.key) {
                "back" -> performGlobalAction(GLOBAL_ACTION_BACK)
                "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
                "recents" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
                "backspace" -> editFocusedText { current ->
                    if (current.isNotEmpty()) current.dropLast(1) else current
                }
                "enter" -> {
                    val focused = findFocusedEditable()
                    if (focused != null && Build.VERSION.SDK_INT >= 30) {
                        val ok = focused.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
                        focused.recycle()
                        ok
                    } else {
                        focused?.recycle()
                        editFocusedText { it + "\n" }
                    }
                }
                else -> false
            }
            "text" -> {
                val addition = msg.text.orEmpty()
                if (addition.isEmpty()) return true
                editFocusedText { current -> current + addition }
            }
            else -> false
        }
    }

    private fun findFocusedEditable(): AccessibilityNodeInfo? {
        val focused = findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
        if (focused != null && focused.isEditable) return focused
        focused?.recycle()
        return null
    }

    private fun editFocusedText(transform: (String) -> String): Boolean {
        val node = findFocusedEditable() ?: return false
        return try {
            val current = node.text?.toString().orEmpty()
            val hint = if (Build.VERSION.SDK_INT >= 26) node.hintText?.toString().orEmpty() else ""
            val effective = if (hint.isNotEmpty() && current == hint) "" else current
            val next = transform(effective)
            val args = Bundle().apply {
                putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, next)
            }
            node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
        } finally {
            node.recycle()
        }
    }

    companion object {
        @Volatile private var instance: PhoneControlService? = null

        val isReady: Boolean get() = instance != null

        fun handleInput(msg: ServerMsg.ScreenInput): Boolean =
            instance?.performRemoteInput(msg) == true
    }
}
