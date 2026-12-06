package com.coucou.android.ui

import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Checkbox
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.coucou.android.app.AppModel
import com.coucou.android.core.Spacing
import com.coucou.android.core.TypeScale
import com.coucou.android.link.LinkState
import com.coucou.android.sync.CoucouNotificationListener
import com.coucou.android.sync.PhoneControlService
import com.coucou.android.sync.ScreenMirrorService
import com.coucou.android.sync.SyncedClip

private enum class SyncTab(val label: String) {
    COPIES("Copies"),
    FILES("Files"),
    NOTIFS("Notifs"),
    SCREEN("Screen"),
}

private data class LaunchableApp(val packageName: String, val label: String)

@Composable
fun SyncHubScreen(
    model: AppModel,
    onBack: () -> Unit,
    onRequestScreenShare: () -> Unit,
) {
    val context = LocalContext.current
    val hub = model.syncHub
    val t = tokens()
    var tab by remember { mutableStateOf(if (hub.screenRequestedByMac) SyncTab.SCREEN else SyncTab.COPIES) }

    LaunchedEffect(hub.screenRequestedByMac) {
        if (hub.screenRequestedByMac) tab = SyncTab.SCREEN
    }

    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        for (u in uris) {
            hub.sendUriToMac(u)
        }
    }

    Column(Modifier.fillMaxSize().padding(horizontal = Gutter)) {
        ScreenTitle("Mac Sync Hub", onBack = onBack)

        // Connection status strip
        Panel(Modifier.padding(bottom = 8.dp)) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = Spacing.INSIDE.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                StateDot(linkDotColor(model))
                Column(Modifier.weight(1f)) {
                    Text(
                        if (model.linkState == LinkState.CONNECTED) "Connected to ${model.desktopName ?: "Mac"}" else "Waiting for Mac on same Wi-Fi",
                        style = TypeScale.BODY.style(t.text.c()),
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    hub.transferStatus?.let { status ->
                        Text(status, style = TypeScale.SECONDARY.style(t.online.c()), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }

        // 4 feature tabs
        Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            for (item in SyncTab.entries) {
                PillButton(
                    item.label,
                    onClick = { tab = item },
                    modifier = Modifier.weight(1f),
                    kind = if (tab == item) PillKind.PRIMARY else PillKind.SECONDARY,
                    sidePadding = 6.dp,
                )
            }
        }

        when (tab) {
            SyncTab.COPIES -> CopiesTabContent(model)
            SyncTab.FILES -> FilesTabContent(model, onPickFiles = { filePicker.launch(arrayOf("*/*")) })
            SyncTab.NOTIFS -> NotifsTabContent(model)
            SyncTab.SCREEN -> ScreenTabContent(
                model = model,
                onRequestScreenShare = onRequestScreenShare,
                onStopMirror = { ScreenMirrorService.stop(context) },
                onOpenAccessibility = {
                    runCatching { context.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) }
                },
            )
        }
    }
}

@Composable
private fun CopiesTabContent(model: AppModel) {
    val hub = model.syncHub
    val t = tokens()
    var showPinned by remember { mutableStateOf(false) }
    val clips = if (showPinned) hub.pinnedClips else hub.recentClips

    LazyColumn(contentPadding = PaddingValues(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(Gap)) {
        item {
            Panel {
                Column(Modifier.padding(Spacing.INSIDE.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        PillButton(
                            "Send Clipboard",
                            onClick = {
                                if (!hub.pushCurrentClipboardToMac()) {
                                    model.message = "Clipboard is empty or sensitive."
                                } else {
                                    model.message = "Sent clipboard to Mac Copies."
                                }
                            },
                            modifier = Modifier.weight(1.3f),
                            kind = PillKind.PRIMARY,
                        )
                        PillButton(
                            "Sync All",
                            onClick = {
                                hub.syncAllToMac()
                                model.message = "Synced copies with Mac."
                            },
                            modifier = Modifier.weight(0.9f),
                            kind = PillKind.SECONDARY,
                        )
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        PillButton("Recent (${hub.recentClips.size})", { showPinned = false }, Modifier.weight(1f), if (!showPinned) PillKind.PRIMARY else PillKind.SECONDARY)
                        PillButton("Pinned (${hub.pinnedClips.size})", { showPinned = true }, Modifier.weight(1f), if (showPinned) PillKind.PRIMARY else PillKind.SECONDARY)
                    }
                }
                RowDivider()
                SettingSwitch(
                    "Auto-copy from Mac",
                    "Automatically place new Mac copies on Android clipboard",
                    hub.autoCopyFromMac,
                ) { hub.setAutoCopyFromMacEnabled(it) }
                RowDivider()
                SettingSwitch(
                    "Auto-sync to Mac",
                    "Automatically sync Android copies to Mac while connected",
                    hub.autoSyncToMac,
                ) { hub.setAutoSyncToMacEnabled(it) }
            }
        }

        if (clips.isEmpty()) {
            item {
                Panel {
                    Text(
                        if (showPinned) "No pinned copies yet. Tap Pin on any copy to keep it across Mac and Android."
                        else "No synced copies yet. Copy text on Mac or tap 'Send Clipboard to Mac'.",
                        Modifier.padding(Spacing.INSIDE.dp),
                        style = TypeScale.SECONDARY.style(t.textDim.c()),
                    )
                }
            }
        } else {
            items(clips, key = { it.id + it.pinned }) { clip ->
                ClipItemCard(
                    clip = clip,
                    onCopy = {
                        hub.copyToSystemClipboard(clip)
                        model.message = "Copied to Android clipboard."
                    },
                    onPin = { hub.togglePin(clip) },
                    onRemove = { hub.removeClip(clip) },
                )
            }
        }
    }
}

@Composable
private fun ClipItemCard(clip: SyncedClip, onCopy: () -> Unit, onPin: () -> Unit, onRemove: () -> Unit) {
    val t = tokens()
    Panel {
        Column(
            Modifier.fillMaxWidth().clickable { onCopy() }.padding(Spacing.INSIDE.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(clip.text, style = TypeScale.BODY.style(t.text.c()), maxLines = 3, overflow = TextOverflow.Ellipsis)
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(clip.source, Modifier.weight(1f), style = TypeScale.SECONDARY.style(t.textDim.c()), maxLines = 1)
                TextButton(onClick = onCopy) { Text("Copy") }
                TextButton(onClick = onPin) { Text(if (clip.pinned) "Unpin" else "Pin") }
                TextButton(onClick = onRemove) { Text("Delete") }
            }
        }
    }
}

@Composable
private fun FilesTabContent(model: AppModel, onPickFiles: () -> Unit) {
    val context = LocalContext.current
    val hub = model.syncHub
    val t = tokens()

    LazyColumn(contentPadding = PaddingValues(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(Gap)) {
        item {
            Panel {
                Column(Modifier.padding(Spacing.INSIDE.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        "Share files or images to Mac Files & Shelf (or use Android Share → Coucou from any app). Files sent from Mac are saved to Downloads/Coucou.",
                        style = TypeScale.SECONDARY.style(t.textDim.c()),
                    )
                    PillButton("Pick & Send Files to Mac", onPickFiles, Modifier.fillMaxWidth(), PillKind.PRIMARY)
                }
            }
        }

        if (hub.fileHistory.isEmpty()) {
            item {
                Panel {
                    Text(
                        "No transferred files in this session yet.",
                        Modifier.padding(Spacing.INSIDE.dp),
                        style = TypeScale.SECONDARY.style(t.textDim.c()),
                    )
                }
            }
        } else {
            items(hub.fileHistory, key = { it.id }) { item ->
                Panel {
                    Row(
                        Modifier.fillMaxWidth().padding(Spacing.INSIDE.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(item.name, style = TypeScale.BODY.style(t.text.c()), maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(
                                "${if (item.fromMac) "From Mac" else "Sent to Mac"} · ${formatBytes(item.sizeBytes)}",
                                style = TypeScale.SECONDARY.style(t.textDim.c()),
                            )
                        }
                        if (item.uriString != null) {
                            TextButton(onClick = {
                                runCatching {
                                    val uri = Uri.parse(item.uriString)
                                    val i = Intent(Intent.ACTION_VIEW).apply {
                                        setDataAndType(uri, item.mime.ifBlank { "*/*" })
                                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                    }
                                    context.startActivity(i)
                                }
                            }) { Text("Open") }
                            TextButton(onClick = {
                                runCatching {
                                    val uri = Uri.parse(item.uriString)
                                    val share = Intent(Intent.ACTION_SEND).apply {
                                        type = item.mime.ifBlank { "*/*" }
                                        putExtra(Intent.EXTRA_STREAM, uri)
                                        clipData = android.content.ClipData.newRawUri(item.name, uri)
                                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                    }
                                    context.startActivity(Intent.createChooser(share, "Share ${item.name}"))
                                }
                            }) { Text("Share") }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun NotifsTabContent(model: AppModel) {
    val context = LocalContext.current
    val hub = model.syncHub
    val t = tokens()
    var query by remember { mutableStateOf("") }
    val listenerReady = CoucouNotificationListener.isConnected

    val installedApps = remember {
        val pm = context.packageManager
        val mainIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val resolved = pm.queryIntentActivities(mainIntent, PackageManager.MATCH_ALL)
        resolved
            .map {
                val pkg = it.activityInfo.packageName
                val label = it.loadLabel(pm)?.toString().orEmpty().ifBlank { pkg }
                LaunchableApp(pkg, label)
            }
            .filter { it.packageName != context.packageName }
            .distinctBy { it.packageName }
            .sortedBy { it.label.lowercase() }
    }

    val filtered = remember(query, installedApps, hub.selectedNotifApps) {
        val q = query.trim().lowercase()
        val base = if (q.isEmpty()) installedApps else installedApps.filter {
            it.label.lowercase().contains(q) || it.packageName.lowercase().contains(q)
        }
        base.sortedWith(compareByDescending<LaunchableApp> { it.packageName in hub.selectedNotifApps }.thenBy { it.label.lowercase() })
    }

    LazyColumn(contentPadding = PaddingValues(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(Gap)) {
        item {
            Panel {
                Column(Modifier.padding(Spacing.INSIDE.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        if (listenerReady) "Notification Access is active (${hub.selectedNotifApps.size} apps selected)."
                        else "Enable Notification Access so Coucou can mirror selected apps to your Mac notch.",
                        style = TypeScale.SECONDARY.style(if (listenerReady) t.online.c() else t.textDim.c()),
                    )
                    if (!listenerReady) {
                        PillButton(
                            "Grant Notification Access",
                            onClick = { runCatching { context.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)) } },
                            modifier = Modifier.fillMaxWidth(),
                            kind = PillKind.PRIMARY,
                        )
                    }
                }
                RowDivider()
                SettingSwitch(
                    "Receive Mac notifications",
                    "Show forwarded Mac alerts on this phone",
                    hub.receiveMacNotifs,
                ) { hub.setReceiveMacNotifsEnabled(it) }
            }
        }

        item {
            OutlinedTextField(
                value = query,
                onValueChange = { query = it },
                label = { Text("Filter apps to mirror to Mac") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
        }

        items(filtered, key = { it.packageName }) { app ->
            val checked = app.packageName in hub.selectedNotifApps
            Panel {
                Row(
                    Modifier.fillMaxWidth().clickable { hub.toggleNotifApp(app.packageName) }.padding(horizontal = Spacing.INSIDE.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(app.label, style = TypeScale.BODY.style(t.text.c()), maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(app.packageName, style = TypeScale.SECONDARY.style(t.textDim.c()), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Checkbox(checked = checked, onCheckedChange = { hub.toggleNotifApp(app.packageName) })
                }
            }
        }
    }
}

@Composable
private fun ScreenTabContent(
    model: AppModel,
    onRequestScreenShare: () -> Unit,
    onStopMirror: () -> Unit,
    onOpenAccessibility: () -> Unit,
) {
    val hub = model.syncHub
    val t = tokens()
    val controlReady = PhoneControlService.isReady || hub.remoteControlReady

    LazyColumn(contentPadding = PaddingValues(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(Gap)) {
        item {
            Panel {
                Column(Modifier.padding(Spacing.INSIDE.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(
                        if (hub.screenMirrorActive) "Sharing phone screen to Mac over encrypted LAN"
                        else if (hub.screenRequestedByMac) "Your Mac requested to view this phone's screen"
                        else "Stream your Android screen to Coucou Mac (LAN only)",
                        style = TypeScale.BODY.style(t.text.c()),
                        fontWeight = FontWeight.SemiBold,
                    )
                    hub.screenError?.let { err ->
                        Text(err, style = TypeScale.SECONDARY.style(t.textDim.c()))
                    }
                    if (hub.screenMirrorActive) {
                        PillButton("Stop Screen Share", onStopMirror, Modifier.fillMaxWidth(), PillKind.DANGER)
                    } else {
                        PillButton("Start Screen Share", onRequestScreenShare, Modifier.fillMaxWidth(), PillKind.PRIMARY)
                    }
                }
            }
        }

        item {
            Panel {
                Column(Modifier.padding(Spacing.INSIDE.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        if (controlReady) "Remote Touch & Keyboard Control: Enabled ✓"
                        else "Remote Touch & Keyboard Control: Off",
                        style = TypeScale.BODY.style(if (controlReady) t.online.c() else t.text.c()),
                        fontWeight = FontWeight.SemiBold,
                    )
                    Text(
                        "Enable Coucou Remote Control in Android Accessibility Settings to tap, swipe, scroll, and type from your Mac keyboard.",
                        style = TypeScale.SECONDARY.style(t.textDim.c()),
                    )
                    PillButton(
                        if (controlReady) "Open Accessibility Settings" else "Enable Remote Touch & Keyboard",
                        onOpenAccessibility,
                        Modifier.fillMaxWidth(),
                        if (controlReady) PillKind.SECONDARY else PillKind.PRIMARY,
                    )
                }
            }
        }
    }
}

private fun formatBytes(bytes: Long): String {
    if (bytes < 1024) return "$bytes B"
    val kb = bytes / 1024.0
    if (kb < 1024) return String.format("%.1f KB", kb)
    return String.format("%.1f MB", kb / 1024.0)
}
