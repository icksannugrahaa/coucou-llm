package com.coucou.android.sync

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Base64
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.app.NotificationCompat
import com.coucou.android.MainActivity
import com.coucou.android.R
import com.coucou.android.link.DesktopLink
import com.coucou.android.link.Protocol
import com.coucou.android.link.ServerMsg
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

data class SyncedClip(
    val id: String,
    val text: String,
    val source: String,
    val pinned: Boolean,
    val ts: Long,
)

data class SyncedFileRecord(
    val id: String,
    val name: String,
    val sizeBytes: Long,
    val fromMac: Boolean,
    val uriString: String?,
    val ts: Long,
    val mime: String = "*/*",
)

/**
 * Coordinates all 4 LAN cross-device capabilities on Android:
 * 1) Cross-platform Copies (Recent + Pin/Kept)
 * 2) Cross-platform File Sharing (Mac Files & Shelf <-> Android Downloads/Coucou)
 * 3) Notification Mirroring (Selected Apps -> Mac + Mac -> Android)
 * 4) Phone Screen Monitor & Remote Touch/Keyboard
 */
class SyncHubStore(
    private val context: Context,
    private val linkProvider: () -> DesktopLink?,
    private val onOngoingRefresh: () -> Unit = {},
) {
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor { r -> Thread(r, "coucou-sync-io").apply { isDaemon = true } }
    private val prefs = context.getSharedPreferences("coucou_cross_sync", Context.MODE_PRIVATE)

    var recentClips by mutableStateOf<List<SyncedClip>>(emptyList()); private set
    var pinnedClips by mutableStateOf<List<SyncedClip>>(emptyList()); private set
    var autoCopyFromMac by mutableStateOf(prefs.getBoolean(KEY_AUTO_COPY, true)); private set
    var autoSyncToMac by mutableStateOf(prefs.getBoolean(KEY_AUTO_SYNC_TO_MAC, true)); private set

    var fileHistory by mutableStateOf<List<SyncedFileRecord>>(emptyList()); private set
    var transferStatus by mutableStateOf<String?>(null); private set

    var selectedNotifApps by mutableStateOf<Set<String>>(prefs.getStringSet(KEY_NOTIF_APPS, emptySet())?.toSet() ?: emptySet()); private set
    var receiveMacNotifs by mutableStateOf(prefs.getBoolean(KEY_RECV_MAC_NOTIFS, true)); private set

    var screenMirrorActive by mutableStateOf(false); private set
    var screenRequestedByMac by mutableStateOf(false); private set
    var screenRequestParams by mutableStateOf(ServerMsg.ScreenControl("start", 440, 55, 10)); private set
    var remoteControlReady by mutableStateOf(false); private set
    var screenError by mutableStateOf<String?>(null); private set

    private data class InboundFile(
        val id: String,
        val name: String,
        val size: Int,
        val mime: String,
        val sha256: String,
        val expectedChunks: Int,
        val chunks: MutableMap<Int, ByteArray> = HashMap(),
    )

    private val inboundFiles = HashMap<String, InboundFile>()
    @Volatile private var lastRemoteClipboardText: String? = null
    @Volatile private var lastAutoSyncedLocalText: String? = null
    private var clipboardListenerRegistered = false
    private val clipboardListener = ClipboardManager.OnPrimaryClipChangedListener {
        if (!autoSyncToMac) return@OnPrimaryClipChangedListener
        if (linkProvider() == null) return@OnPrimaryClipChangedListener
        syncClipboardIfChanged()
    }

    init {
        loadClips()
        loadFiles()
        main.post { startClipboardWatcher() }
    }

    // MARK: - Settings

    fun setAutoCopyFromMacEnabled(on: Boolean) {
        autoCopyFromMac = on
        prefs.edit().putBoolean(KEY_AUTO_COPY, on).apply()
    }

    fun setAutoSyncToMacEnabled(on: Boolean) {
        autoSyncToMac = on
        prefs.edit().putBoolean(KEY_AUTO_SYNC_TO_MAC, on).apply()
    }

    private fun startClipboardWatcher() {
        if (clipboardListenerRegistered) return
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        runCatching {
            cm.addPrimaryClipChangedListener(clipboardListener)
            clipboardListenerRegistered = true
        }
    }

    fun setReceiveMacNotifsEnabled(on: Boolean) {
        receiveMacNotifs = on
        prefs.edit().putBoolean(KEY_RECV_MAC_NOTIFS, on).apply()
    }

    fun toggleNotifApp(packageName: String) {
        val next = selectedNotifApps.toMutableSet()
        if (!next.add(packageName)) next.remove(packageName)
        selectedNotifApps = next
        prefs.edit().putStringSet(KEY_NOTIF_APPS, next).apply()
    }

    fun isNotifAppSelected(packageName: String): Boolean = packageName in selectedNotifApps

    // MARK: - 1. Cross-Platform Copies

    fun syncClipboardIfChanged(): Boolean {
        if (!autoSyncToMac || linkProvider() == null) return false
        return pushCurrentClipboardToMac(skipDuplicateLocal = true)
    }

    fun pushCurrentClipboardToMac(skipDuplicateLocal: Boolean = false): Boolean {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return false
        val clip = runCatching { cm.primaryClip }.getOrNull() ?: return false
        // Skip sensitive/password clips on Android 13+
        if (Build.VERSION.SDK_INT >= 33 && clip.description.extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true) {
            return false
        }
        val text = clip.getItemAt(0)?.coerceToText(context)?.toString()?.trim().orEmpty()
        if (text.isEmpty() || text.length > Protocol.MAX_CLIP_CHARS) return false
        if (text == lastRemoteClipboardText) return false
        if (skipDuplicateLocal && text == lastAutoSyncedLocalText) return false
        lastAutoSyncedLocalText = text
        return pushTextToMac(text, pinned = false)
    }

    fun pushTextToMac(text: String, pinned: Boolean): Boolean {
        val clean = text.trim()
        if (clean.isEmpty() || clean.length > Protocol.MAX_CLIP_CHARS) return false
        val now = System.currentTimeMillis()
        val item = SyncedClip(UUID.randomUUID().toString(), clean, Build.MODEL.ifBlank { "Android" }, pinned, now)
        upsertClip(item)
        return linkProvider()?.sendClipSync(item.id, item.text, item.source, item.pinned, item.ts) == true
    }

    fun copyToSystemClipboard(clip: SyncedClip) {
        copyTextFromNotification(clip.text)
    }

    fun copyTextFromNotification(text: String) {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        lastRemoteClipboardText = text
        lastAutoSyncedLocalText = text
        cm.setPrimaryClip(ClipData.newPlainText("Coucou Copy", text))
    }

    fun togglePin(clip: SyncedClip) {
        val nextPinned = !clip.pinned
        applyLocalPin(clip.text, nextPinned)
        linkProvider()?.sendClipPin(clip.id, clip.text, nextPinned)
    }

    fun pinTextFromNotification(text: String) {
        val clean = text.trim()
        if (clean.isEmpty()) return
        applyLocalPin(clean, true)
        val clip = pinnedClips.firstOrNull { it.text == clean }
        linkProvider()?.sendClipPin(clip?.id ?: UUID.randomUUID().toString(), clean, true)
        onOngoingRefresh()
    }

    fun syncAllToMac() {
        val link = linkProvider() ?: return
        for (clip in pinnedClips.take(25).asReversed()) {
            link.sendClipSync(clip.id, clip.text, clip.source, true, clip.ts)
        }
        for (clip in recentClips.take(15).asReversed()) {
            link.sendClipSync(clip.id, clip.text, clip.source, false, clip.ts)
        }
        main.post { syncClipboardIfChanged() }
    }

    fun latestMacClip(): SyncedClip? {
        val localSource = Build.MODEL.ifBlank { "Android" }
        return recentClips.firstOrNull { it.source != localSource && it.source != "Android" }
            ?: pinnedClips.firstOrNull { it.source != localSource && it.source != "Android" }
            ?: recentClips.firstOrNull()
            ?: pinnedClips.firstOrNull()
    }

    fun latestClipPreview(): String? = latestMacClip()?.text

    fun latestMacFile(): SyncedFileRecord? =
        fileHistory.firstOrNull { it.fromMac && !it.uriString.isNullOrBlank() }

    fun removeClip(clip: SyncedClip) {
        recentClips = recentClips.filterNot { it.text == clip.text }
        pinnedClips = pinnedClips.filterNot { it.text == clip.text }
        saveClips()
        linkProvider()?.sendClipRemove(clip.id, clip.text)
    }

    fun onRemoteClipSync(msg: ServerMsg.ClipSync) {
        main.post {
            val item = SyncedClip(msg.id, msg.text, msg.app ?: "Mac", msg.pinned, if (msg.ts > 0) msg.ts else System.currentTimeMillis())
            upsertClip(item)
            onOngoingRefresh()
            if (!msg.silent && autoCopyFromMac && !msg.pinned) {
                copyToSystemClipboard(item)
            }
        }
    }

    fun onRemoteClipPin(msg: ServerMsg.ClipPin) {
        main.post { applyLocalPin(msg.text, msg.pinned) }
    }

    fun onRemoteClipRemove(msg: ServerMsg.ClipRemove) {
        main.post {
            if (msg.text.isNotEmpty()) {
                recentClips = recentClips.filterNot { it.text == msg.text }
                pinnedClips = pinnedClips.filterNot { it.text == msg.text }
            } else {
                recentClips = recentClips.filterNot { it.id == msg.id }
                pinnedClips = pinnedClips.filterNot { it.id == msg.id }
            }
            saveClips()
        }
    }

    private fun upsertClip(item: SyncedClip) {
        if (item.pinned) {
            pinnedClips = listOf(item) + pinnedClips.filterNot { it.text == item.text }.take(49)
            recentClips = recentClips.filterNot { it.text == item.text }
        } else {
            recentClips = listOf(item) + recentClips.filterNot { it.text == item.text }.take(49)
        }
        saveClips()
    }

    private fun applyLocalPin(text: String, pinned: Boolean) {
        val clean = text.trim()
        if (clean.isEmpty()) return
        if (pinned) {
            val existing = recentClips.firstOrNull { it.text == clean }
                ?: pinnedClips.firstOrNull { it.text == clean }
                ?: SyncedClip(UUID.randomUUID().toString(), clean, "Mac", true, System.currentTimeMillis())
            recentClips = recentClips.filterNot { it.text == clean }
            pinnedClips = listOf(existing.copy(pinned = true)) + pinnedClips.filterNot { it.text == clean }.take(49)
        } else {
            val existing = pinnedClips.firstOrNull { it.text == clean }
            pinnedClips = pinnedClips.filterNot { it.text == clean }
            if (existing != null) {
                recentClips = listOf(existing.copy(pinned = false)) + recentClips.filterNot { it.text == clean }.take(49)
            }
        }
        saveClips()
    }

    private fun loadClips() {
        runCatching {
            recentClips = decodeClipList(prefs.getString(KEY_RECENT_CLIPS, null))
            pinnedClips = decodeClipList(prefs.getString(KEY_PINNED_CLIPS, null))
        }
    }

    private fun saveClips() {
        prefs.edit()
            .putString(KEY_RECENT_CLIPS, encodeClipList(recentClips))
            .putString(KEY_PINNED_CLIPS, encodeClipList(pinnedClips))
            .apply()
    }

    private fun loadFiles() {
        runCatching {
            fileHistory = decodeFileList(prefs.getString(KEY_FILE_HISTORY, null))
        }
    }

    private fun saveFiles() {
        prefs.edit()
            .putString(KEY_FILE_HISTORY, encodeFileList(fileHistory))
            .apply()
    }

    // MARK: - 2. Cross-Platform File Sharing

    fun sendUriToMac(uri: Uri) {
        val link = linkProvider() ?: run {
            showStatus("Not connected to Mac")
            return
        }
        io.execute {
            val name = queryFileName(uri) ?: "file-${System.currentTimeMillis()}"
            val mime = context.contentResolver.getType(uri) ?: "application/octet-stream"
            val bytes = runCatching {
                context.contentResolver.openInputStream(uri)?.use { input ->
                    val out = ByteArrayOutputStream()
                    val buf = ByteArray(16 * 1024)
                    var total = 0
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        total += n
                        if (total > Protocol.MAX_TRANSFER_BYTES) return@use null
                        out.write(buf, 0, n)
                    }
                    out.toByteArray()
                }
            }.getOrNull()

            if (bytes == null) {
                showStatus("File unreadable or exceeds 25 MB limit")
                return@execute
            }

            val id = UUID.randomUUID().toString()
            val sha = sha256Hex(bytes)
            val chunkSize = Protocol.FILE_CHUNK_RAW_BYTES
            val totalChunks = maxOf(1, (bytes.size + chunkSize - 1) / chunkSize)
            showStatus("Sending $name…")

            if (!link.sendFileStart(id, name, bytes.size, mime, sha, totalChunks)) {
                showStatus("Mac Files & Shelf capability not active")
                return@execute
            }
            for (seq in 0 until totalChunks) {
                val start = seq * chunkSize
                val end = minOf(bytes.size, start + chunkSize)
                val slice = bytes.copyOfRange(start, end)
                val b64 = Base64.encodeToString(slice, Base64.NO_WRAP)
                if (!link.sendFileChunk(id, seq, b64)) {
                    showStatus("Connection interrupted while sending $name")
                    return@execute
                }
                if (seq % 8 == 7) Thread.sleep(10)
            }
            link.sendFileEnd(id)
            main.post {
                fileHistory = listOf(SyncedFileRecord(id, name, bytes.size.toLong(), false, uri.toString(), System.currentTimeMillis(), mime)) + fileHistory.take(29)
                saveFiles()
                showStatus("Sent $name to Mac Files & Shelf ✓")
            }
        }
    }

    fun onRemoteFileStart(msg: ServerMsg.FileStart) {
        synchronized(inboundFiles) {
            inboundFiles[msg.id] = InboundFile(msg.id, msg.name, msg.size, msg.mime, msg.sha256.lowercase(), msg.chunks)
        }
        showStatus("Receiving ${msg.name} from Mac…")
    }

    fun onRemoteFileChunk(msg: ServerMsg.FileChunk) {
        val bytes = runCatching { Base64.decode(msg.data, Base64.DEFAULT) }.getOrNull() ?: return
        synchronized(inboundFiles) {
            inboundFiles[msg.id]?.chunks?.put(msg.seq, bytes)
        }
    }

    fun onRemoteFileEnd(msg: ServerMsg.FileEnd) {
        val transfer = synchronized(inboundFiles) { inboundFiles.remove(msg.id) } ?: return
        io.execute {
            val out = ByteArrayOutputStream(transfer.size)
            for (seq in 0 until transfer.expectedChunks) {
                val part = transfer.chunks[seq]
                if (part == null) {
                    linkProvider()?.sendFileAck(transfer.id, false, "missing chunk $seq")
                    showStatus("Failed receiving ${transfer.name}")
                    return@execute
                }
                out.write(part)
            }
            val data = out.toByteArray()
            if (transfer.sha256.isNotEmpty() && sha256Hex(data) != transfer.sha256) {
                linkProvider()?.sendFileAck(transfer.id, false, "checksum mismatch")
                showStatus("Checksum error for ${transfer.name}")
                return@execute
            }
            val savedUri = saveReceivedFile(transfer.name, transfer.mime, data)
            if (savedUri == null) {
                linkProvider()?.sendFileAck(transfer.id, false, "could not write file")
                showStatus("Could not save ${transfer.name}")
                return@execute
            }
            linkProvider()?.sendFileAck(transfer.id, true, null)
            main.post {
                fileHistory = listOf(
                    SyncedFileRecord(transfer.id, transfer.name, data.size.toLong(), true, savedUri.toString(), System.currentTimeMillis(), transfer.mime),
                ) + fileHistory.take(29)
                saveFiles()
                showStatus("Saved ${transfer.name} to Downloads/Coucou ✓")
                postIncomingFileNotification(transfer.name, transfer.mime, data, savedUri)
                onOngoingRefresh()
            }
        }
    }

    fun onRemoteFileAck(msg: ServerMsg.FileAck) {
        if (!msg.ok && !msg.error.isNullOrBlank()) {
            showStatus("Mac rejected file: ${msg.error}")
        }
    }

    private fun saveReceivedFile(name: String, mime: String, data: ByteArray): Uri? {
        return if (Build.VERSION.SDK_INT >= 29) {
            runCatching {
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, name)
                    put(MediaStore.Downloads.MIME_TYPE, mime)
                    put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/Coucou")
                    put(MediaStore.Downloads.IS_PENDING, 1)
                }
                val resolver = context.contentResolver
                val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: return null
                resolver.openOutputStream(uri)?.use { it.write(data) }
                values.clear()
                values.put(MediaStore.Downloads.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
                uri
            }.getOrNull()
        } else {
            runCatching {
                val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), "Coucou")
                dir.mkdirs()
                val target = File(dir, name)
                FileOutputStream(target).use { it.write(data) }
                Uri.fromFile(target)
            }.getOrNull()
        }
    }

    // MARK: - 3. Cross-Platform Notifications

    fun onRemoteMacNotif(msg: ServerMsg.MacNotif) {
        if (!receiveMacNotifs) return
        val title = if (msg.title.isNotBlank()) "${msg.app}: ${msg.title}" else msg.app
        postSystemNotification(title, msg.text, CHANNEL_MAC_NOTIFS)
    }

    fun onRemotePhoneNotifDismiss(id: String) {
        CoucouNotificationListener.dismissFromMac(id)
    }

    fun onRemotePhoneNotifReply(id: String, text: String) {
        CoucouNotificationListener.replyFromMac(context, id, text)
    }

    fun sendPhoneNotifToMac(id: String, pkg: String, app: String, title: String, text: String, ts: Long, canReply: Boolean) {
        linkProvider()?.sendPhoneNotif(id, pkg, app, title, text, ts, canReply)
    }

    fun sendPhoneNotifRemovedToMac(id: String) {
        linkProvider()?.sendPhoneNotifRemoved(id)
    }

    // MARK: - 4. Phone Screen Monitor & Remote Touch/Keyboard

    fun refreshControlReady() {
        val ready = PhoneControlService.isReady
        main.post {
            remoteControlReady = ready
            if (screenMirrorActive) {
                linkProvider()?.sendScreenState(true, ScreenMirrorService.lastWidth, ScreenMirrorService.lastHeight, ready, null)
            }
        }
    }

    fun onRemoteScreenControl(msg: ServerMsg.ScreenControl) {
        main.post {
            if (msg.action == "stop") {
                screenRequestedByMac = false
                ScreenMirrorService.stop(context)
                setScreenMirrorState(false, 0, 0, null)
            } else {
                screenRequestParams = msg
                if (ScreenMirrorService.isRunning) {
                    linkProvider()?.sendScreenState(true, ScreenMirrorService.lastWidth, ScreenMirrorService.lastHeight, PhoneControlService.isReady, null)
                } else {
                    screenRequestedByMac = true
                    postSystemNotification(
                        "Mac requested Screen Monitor",
                        "Open Coucou → Sync Hub → Screen Mirror to allow sharing your screen.",
                        CHANNEL_MAC_NOTIFS,
                    )
                    linkProvider()?.sendScreenState(false, 0, 0, PhoneControlService.isReady, "Tap 'Start Screen Share' on your Android phone to approve.")
                }
            }
        }
    }

    fun onRemoteScreenInput(msg: ServerMsg.ScreenInput) {
        if (!PhoneControlService.handleInput(msg)) {
            linkProvider()?.sendScreenState(
                screenMirrorActive,
                ScreenMirrorService.lastWidth,
                ScreenMirrorService.lastHeight,
                false,
                "Enable Coucou Remote Control in Android Accessibility Settings to control touch/keyboard.",
            )
        }
    }

    fun setScreenMirrorState(active: Boolean, width: Int, height: Int, error: String?) {
        main.post {
            screenMirrorActive = active
            if (active) screenRequestedByMac = false
            screenError = error
            remoteControlReady = PhoneControlService.isReady
            linkProvider()?.sendScreenState(active, width, height, PhoneControlService.isReady, error)
            onOngoingRefresh()
        }
    }

    fun sendScreenFrame(seq: Int, width: Int, height: Int, base64Jpeg: String): Boolean {
        return linkProvider()?.sendScreenFrame(seq, width, height, base64Jpeg) == true
    }

    fun onDisconnected() {
        main.post {
            screenRequestedByMac = false
            if (ScreenMirrorService.isRunning) ScreenMirrorService.stop(context)
            screenMirrorActive = false
        }
    }

    // MARK: - Helpers

    private fun showStatus(text: String) {
        main.post {
            transferStatus = text
            main.postDelayed({ if (transferStatus == text) transferStatus = null }, 3200)
        }
    }

    private fun postIncomingClipNotification(clip: SyncedClip) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_CLIPS, "Copied from Mac", NotificationManager.IMPORTANCE_HIGH),
            )
        }
        val openIntent = Intent(context, com.coucou.android.app.LaunchActivity::class.java)
            .putExtra(com.coucou.android.app.LaunchActivity.EXTRA_SYNC_ACTION, com.coucou.android.core.PendingLaunch.SyncAction.OPEN_HUB.key)
        val openPi = PendingIntent.getActivity(context, 7101, openIntent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

        val copyIntent = Intent(context, com.coucou.android.app.ActionReceiver::class.java)
            .setAction(com.coucou.android.app.Notifications.ACTION_COPY_CLIP)
            .putExtra(com.coucou.android.app.Notifications.EXTRA_CLIP_TEXT, clip.text)
        val copyPi = PendingIntent.getBroadcast(context, 7102, copyIntent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

        val pinIntent = Intent(context, com.coucou.android.app.ActionReceiver::class.java)
            .setAction(com.coucou.android.app.Notifications.ACTION_PIN_CLIP)
            .putExtra(com.coucou.android.app.Notifications.EXTRA_CLIP_TEXT, clip.text)
        val pinPi = PendingIntent.getBroadcast(context, 7103, pinIntent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

        val sendCopyIntent = Intent(context, QuickClipboardPushActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION)
        val sendCopyPi = PendingIntent.getActivity(context, 7104, sendCopyIntent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

        val preview = clip.text.replace('\n', ' ').take(180)
        val n = NotificationCompat.Builder(context, CHANNEL_CLIPS)
            .setSmallIcon(R.drawable.ic_stat_mochi)
            .setContentTitle("Copied on Mac · ${clip.source}")
            .setContentText(preview)
            .setStyle(NotificationCompat.BigTextStyle().bigText(clip.text.take(800)))
            .setAutoCancel(true)
            .setContentIntent(openPi)
            .addAction(0, "Copy", copyPi)
            .addAction(0, "Pin", pinPi)
            .addAction(0, "Send Copy", sendCopyPi)
            .build()
        runCatching { nm.notify(NOTIF_LAST_CLIP_ID, n) }
    }

    private fun postIncomingFileNotification(name: String, mime: String, data: ByteArray, uri: Uri) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_FILES, "Files from Mac", NotificationManager.IMPORTANCE_HIGH),
            )
        }
        val effectiveMime = mime.ifBlank { "*/*" }
        val viewIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, effectiveMime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        val reqCode = ((System.currentTimeMillis() % 10_000).toInt()) + 7200
        val openPi = PendingIntent.getActivity(context, reqCode, viewIntent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

        val shareIntent = Intent(Intent.ACTION_SEND).apply {
            type = effectiveMime
            putExtra(Intent.EXTRA_STREAM, uri)
            clipData = ClipData.newRawUri(name, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        val chooser = Intent.createChooser(shareIntent, "Share $name")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        val sharePi = PendingIntent.getActivity(context, reqCode + 1, chooser, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

        val sendBackIntent = Intent(context, com.coucou.android.app.LaunchActivity::class.java)
            .putExtra(com.coucou.android.app.LaunchActivity.EXTRA_SYNC_ACTION, com.coucou.android.core.PendingLaunch.SyncAction.PICK_FILE.key)
        val sendBackPi = PendingIntent.getActivity(context, reqCode + 2, sendBackIntent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

        val sizeLabel = if (data.size < 1024) "${data.size} B"
        else if (data.size < 1024 * 1024) String.format("%.1f KB", data.size / 1024.0)
        else String.format("%.1f MB", data.size / (1024.0 * 1024.0))

        val builder = NotificationCompat.Builder(context, CHANNEL_FILES)
            .setSmallIcon(R.drawable.ic_stat_mochi)
            .setContentTitle("File from Mac")
            .setContentText("$name · $sizeLabel")
            .setAutoCancel(true)
            .setContentIntent(openPi)
            .addAction(0, "Open", openPi)
            .addAction(0, "Share", sharePi)
            .addAction(0, "Send File", sendBackPi)

        if (mime.startsWith("image/")) {
            val opts = BitmapFactory.Options().apply { inSampleSize = 2 }
            val bmp = runCatching { BitmapFactory.decodeByteArray(data, 0, data.size, opts) }.getOrNull()
            if (bmp != null) {
                builder.setLargeIcon(bmp)
                builder.setStyle(NotificationCompat.BigPictureStyle().bigPicture(bmp).setSummaryText("$name · $sizeLabel"))
            }
        }
        runCatching { nm.notify(reqCode, builder.build()) }
    }

    private fun postSystemNotification(title: String, body: String, channelId: String) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (Build.VERSION.SDK_INT >= 26) {
            val name = if (channelId == CHANNEL_FILES) "Files from Mac" else "Mac Notifications"
            nm.createNotificationChannel(NotificationChannel(channelId, name, NotificationManager.IMPORTANCE_HIGH))
        }
        val pi = PendingIntent.getActivity(
            context,
            0,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val n = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.ic_stat_mochi)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setContentIntent(pi)
            .build()
        runCatching { nm.notify((System.currentTimeMillis() % 100_000).toInt() + 7000, n) }
    }

    private fun queryFileName(uri: Uri): String? {
        return runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        }.getOrNull()
    }

    companion object {
        private const val KEY_AUTO_COPY = "auto_copy_from_mac"
        private const val KEY_AUTO_SYNC_TO_MAC = "auto_sync_to_mac"
        private const val KEY_RECV_MAC_NOTIFS = "recv_mac_notifs"
        private const val KEY_NOTIF_APPS = "selected_notif_apps"
        private const val KEY_RECENT_CLIPS = "recent_clips_json"
        private const val KEY_PINNED_CLIPS = "pinned_clips_json"
        private const val KEY_FILE_HISTORY = "file_history_json"
        private const val CHANNEL_CLIPS = "coucou_mac_clips"
        private const val CHANNEL_FILES = "coucou_mac_files"
        private const val CHANNEL_MAC_NOTIFS = "coucou_mac_notifs"
        private const val NOTIF_LAST_CLIP_ID = 7100

        fun sha256Hex(data: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }

        fun encodeClipList(list: List<SyncedClip>): String {
            val arr = JSONArray()
            for (c in list) {
                arr.put(JSONObject().put("id", c.id).put("text", c.text).put("source", c.source).put("pinned", c.pinned).put("ts", c.ts))
            }
            return arr.toString()
        }

        fun decodeClipList(raw: String?): List<SyncedClip> {
            if (raw.isNullOrBlank()) return emptyList()
            val arr = JSONArray(raw)
            return (0 until arr.length()).mapNotNull { i ->
                val o = arr.optJSONObject(i) ?: return@mapNotNull null
                val id = o.optString("id", "")
                val text = o.optString("text", "")
                if (id.isEmpty() || text.isEmpty()) null
                else SyncedClip(id, text, o.optString("source", "Mac"), o.optBoolean("pinned", false), o.optLong("ts", 0L))
            }
        }

        fun encodeFileList(list: List<SyncedFileRecord>): String {
            val arr = JSONArray()
            for (f in list) {
                arr.put(
                    JSONObject()
                        .put("id", f.id)
                        .put("name", f.name)
                        .put("size", f.sizeBytes)
                        .put("fromMac", f.fromMac)
                        .put("uri", f.uriString ?: "")
                        .put("ts", f.ts)
                        .put("mime", f.mime),
                )
            }
            return arr.toString()
        }

        fun decodeFileList(raw: String?): List<SyncedFileRecord> {
            if (raw.isNullOrBlank()) return emptyList()
            val arr = JSONArray(raw)
            return (0 until arr.length()).mapNotNull { i ->
                val o = arr.optJSONObject(i) ?: return@mapNotNull null
                val id = o.optString("id", "")
                val name = o.optString("name", "")
                if (id.isEmpty() || name.isEmpty()) null
                else SyncedFileRecord(
                    id = id,
                    name = name,
                    sizeBytes = o.optLong("size", 0L),
                    fromMac = o.optBoolean("fromMac", true),
                    uriString = o.optString("uri", "").ifBlank { null },
                    ts = o.optLong("ts", 0L),
                    mime = o.optString("mime", "*/*").ifBlank { "*/*" },
                )
            }
        }
    }
}
