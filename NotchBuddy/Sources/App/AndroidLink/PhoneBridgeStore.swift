#if !APPSTORE
import AppKit
import ApplicationServices
import CryptoKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct PhoneMirroredNotification: Identifiable, Equatable, Sendable {
    let id: String
    let device: String
    let pkg: String
    let app: String
    let title: String
    let text: String
    let date: Date
    let canReply: Bool
}

@MainActor
final class PhoneBridgeStore: ObservableObject {
    static let shared = PhoneBridgeStore()

    // Connection state
    @Published private(set) var connectedCount: Int = 0
    @Published private(set) var connectedDevices: [String] = []
    @Published private(set) var negotiatedCaps = AndroidLinkCaps()

    // Mirrored notifications (Android → Mac)
    @Published private(set) var notifications: [PhoneMirroredNotification] = []

    // Mac → Android notification forwarding settings
    private static let macForwardKey = "androidLinkMacForwardNotifs"
    private static let macBannerExpKey = "androidLinkMacBannerExperimental"
    private static let macBannerAppsKey = "androidLinkMacBannerApps"

    @Published var forwardMacToPhone: Bool {
        didSet {
            UserDefaults.standard.set(forwardMacToPhone, forKey: Self.macForwardKey)
            updateBannerWatcher()
        }
    }
    @Published var forwardMacBannersExperimental: Bool {
        didSet {
            UserDefaults.standard.set(forwardMacBannersExperimental, forKey: Self.macBannerExpKey)
            updateBannerWatcher()
        }
    }
    /// Comma-separated Mac app filter for experimental banner forwarding (empty = all banners).
    @Published var macBannerAppFilter: String {
        didSet { UserDefaults.standard.set(macBannerAppFilter, forKey: Self.macBannerAppsKey) }
    }

    // File transfer state
    @Published private(set) var activeTransferText: String? = nil
    @Published private(set) var activeTransferProgress: Double? = nil

    // Phone screen monitor state
    @Published private(set) var screenActive = false
    @Published private(set) var screenWidth = 0
    @Published private(set) var screenHeight = 0
    @Published private(set) var controlReady = false
    @Published private(set) var screenError: String? = nil
    @Published private(set) var latestFrame: NSImage? = nil
    @Published private(set) var approxFps = 0

    var isConnected: Bool { connectedCount > 0 }
    var primaryDeviceName: String { connectedDevices.first ?? "Android" }
    var canSyncClipboard: Bool { isConnected && negotiatedCaps.clipboard }
    var canShareFiles: Bool { isConnected && negotiatedCaps.files }
    var canMirrorNotifications: Bool { isConnected && negotiatedCaps.notifications }
    var canMonitorScreen: Bool { isConnected && negotiatedCaps.screen }

    private struct InboundFileTransfer {
        let id: String
        let device: String
        let name: String
        let expectedSize: Int
        let expectedSha256: String
        let expectedChunks: Int
        var chunks: [Int: Data] = [:]
    }

    private var inboundFiles: [String: InboundFileTransfer] = [:]
    private var frameTimestamps: [Date] = []
    private var recentMacNotifHashes: [String: Date] = [:]
    private var bannerTimer: Timer?
    private var seenBannerKeys: Set<String> = []

    private init() {
        forwardMacToPhone = UserDefaults.standard.object(forKey: Self.macForwardKey) as? Bool ?? true
        forwardMacBannersExperimental = UserDefaults.standard.bool(forKey: Self.macBannerExpKey)
        macBannerAppFilter = UserDefaults.standard.string(forKey: Self.macBannerAppsKey) ?? ""
    }

    // MARK: - Connection lifecycle

    func updateClients(count: Int, devices: [String], caps: AndroidLinkCaps) {
        connectedCount = count
        connectedDevices = devices
        negotiatedCaps = caps
        if count == 0 {
            screenActive = false
            controlReady = false
            approxFps = 0
            inboundFiles.removeAll()
        }
        updateBannerWatcher()
    }

    // MARK: - Notifications (Android → Mac)

    func receivePhoneNotification(
        device: String, id: String, pkg: String, app: String,
        title: String, text: String, ts: UInt64, canReply: Bool
    ) {
        let date = ts > 0 ? Date(timeIntervalSince1970: TimeInterval(ts) / 1000.0) : Date()
        let item = PhoneMirroredNotification(
            id: id, device: device, pkg: pkg, app: app.isEmpty ? pkg : app,
            title: title, text: text, date: date, canReply: canReply
        )
        notifications.removeAll { $0.id == id }
        notifications.insert(item, at: 0)
        if notifications.count > 50 {
            notifications = Array(notifications.prefix(50))
        }
        if AppState.shared.soundEnabled {
            SoundEngine.shared.play("tick")
        }
    }

    func removePhoneNotification(id: String) {
        notifications.removeAll { $0.id == id }
    }

    func dismissOnPhone(id: String) {
        notifications.removeAll { $0.id == id }
        AndroidLinkService.shared.sendNotificationLine(["type": "phoneNotifDismiss", "id": id])
    }

    func replyOnPhone(id: String, text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        AndroidLinkService.shared.sendNotificationLine(["type": "phoneNotifReply", "id": id, "text": AndroidLinkProtocol.clip(clean, 1000)])
    }

    func clearNotifications() {
        notifications.removeAll()
    }

    // MARK: - Notifications (Mac → Android)

    func forwardMacNotification(app: String, title: String, text: String) {
        guard canMirrorNotifications, forwardMacToPhone else { return }
        let cleanApp = AndroidLinkProtocol.clip(app.trimmingCharacters(in: .whitespacesAndNewlines), 64)
        let cleanTitle = AndroidLinkProtocol.clip(title.trimmingCharacters(in: .whitespacesAndNewlines), 160)
        let cleanText = AndroidLinkProtocol.clip(text.trimmingCharacters(in: .whitespacesAndNewlines), 500)
        guard !cleanTitle.isEmpty || !cleanText.isEmpty else { return }

        let dedupKey = "\(cleanApp)|\(cleanTitle)|\(cleanText)"
        let now = Date()
        recentMacNotifHashes = recentMacNotifHashes.filter { now.timeIntervalSince($0.value) < 15 }
        if recentMacNotifHashes[dedupKey] != nil { return }
        recentMacNotifHashes[dedupKey] = now

        AndroidLinkService.shared.sendNotificationLine([
            "type": "macNotif",
            "id": UUID().uuidString,
            "app": cleanApp.isEmpty ? "Mac" : cleanApp,
            "title": cleanTitle,
            "text": cleanText,
            "ts": AndroidLinkProtocol.nowMs(),
        ])
    }

    /// Experimental best-effort macOS NotificationCenter banner reader (requires Accessibility permission).
    private func updateBannerWatcher() {
        let shouldRun = canMirrorNotifications && forwardMacToPhone && forwardMacBannersExperimental
        if !shouldRun {
            bannerTimer?.invalidate()
            bannerTimer = nil
            seenBannerKeys.removeAll()
            return
        }
        guard bannerTimer == nil else { return }
        let t = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollMacBanners() }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        bannerTimer = t
    }

    private func pollMacBanners() {
        guard AXIsProcessTrusted() else { return }
        guard let ncApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first else { return }
        let appElement = AXUIElementCreateApplication(ncApp.processIdentifier)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else { return }

        let allowedApps = macBannerAppFilter
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }

        var activeKeys: Set<String> = []
        for win in windows {
            var texts: [String] = []
            Self.collectAXTexts(from: win, depth: 0, into: &texts)
            let cleaned = texts
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard cleaned.count >= 2 else { continue }
            let appName = cleaned[0]
            let title = cleaned[1]
            let body = cleaned.dropFirst(2).joined(separator: " ")
            if appName.lowercased() == "coucou" { continue }
            if !allowedApps.isEmpty {
                let hay = "\(appName) \(title)".lowercased()
                guard allowedApps.contains(where: { hay.contains($0) }) else { continue }
            }
            let key = "\(appName)|\(title)|\(body)"
            activeKeys.insert(key)
            if !seenBannerKeys.contains(key) {
                seenBannerKeys.insert(key)
                forwardMacNotification(app: appName, title: title, text: body)
            }
        }
        seenBannerKeys = seenBannerKeys.intersection(activeKeys)
    }

    private static func collectAXTexts(from element: AXUIElement, depth: Int, into out: inout [String]) {
        guard depth < 8, out.count < 8 else { return }
        var roleRef: CFTypeRef?
        let role = (AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success) ? (roleRef as? String) : nil
        if role == kAXStaticTextRole as String {
            var valRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valRef) == .success,
               let s = valRef as? String, !s.isEmpty {
                out.append(s)
            }
        }
        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement] {
            for child in children {
                collectAXTexts(from: child, depth: depth + 1, into: &out)
            }
        }
    }

    // MARK: - File Transfer (Mac ↔ Android)

    func sendFileToPhone(_ url: URL) {
        guard canShareFiles else {
            showTemporaryStatus("Android phone not connected")
            return
        }
        let name = url.lastPathComponent
        Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else {
                await MainActor.run { self.showTemporaryStatus("Cannot read \(name)") }
                return
            }
            guard data.count <= AndroidLinkProtocol.maxTransferBytes else {
                await MainActor.run { self.showTemporaryStatus("\(name) exceeds 25 MB limit") }
                return
            }
            let id = UUID().uuidString
            let sha = AndroidLinkProtocol.sha256Hex(data)
            let chunkSize = AndroidLinkProtocol.fileChunkRawBytes
            let totalChunks = max(1, (data.count + chunkSize - 1) / chunkSize)
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"

            await MainActor.run {
                self.activeTransferText = "Sending \(name)…"
                self.activeTransferProgress = 0.02
                AndroidLinkService.shared.sendFileLine([
                    "type": "fileStart",
                    "id": id,
                    "name": name,
                    "size": data.count,
                    "mime": mime,
                    "sha256": sha,
                    "chunks": totalChunks,
                ])
            }

            for seq in 0..<totalChunks {
                let start = seq * chunkSize
                let end = min(data.count, start + chunkSize)
                let slice = data.subdata(in: start..<end)
                let b64 = slice.base64EncodedString()
                let progress = Double(seq + 1) / Double(totalChunks)
                await MainActor.run {
                    AndroidLinkService.shared.sendFileLine([
                        "type": "fileChunk",
                        "id": id,
                        "seq": seq,
                        "data": b64,
                    ])
                    self.activeTransferProgress = progress
                }
                if seq % 8 == 7 {
                    try? await Task.sleep(for: .milliseconds(12))
                }
            }

            await MainActor.run {
                AndroidLinkService.shared.sendFileLine(["type": "fileEnd", "id": id])
                self.showTemporaryStatus("Sent \(name) to \(self.primaryDeviceName) ✓")
            }
        }
    }

    func receiveFileStart(device: String, id: String, name: String, size: Int, mime: String, sha256: String, chunks: Int) {
        let safeName = URL(fileURLWithPath: name).lastPathComponent
        inboundFiles[id] = InboundFileTransfer(
            id: id, device: device, name: safeName.isEmpty ? "file" : safeName,
            expectedSize: size, expectedSha256: sha256.lowercased(), expectedChunks: chunks
        )
        activeTransferText = "Receiving \(safeName) from \(device)…"
        activeTransferProgress = 0.05
    }

    func receiveFileChunk(id: String, seq: Int, data: String) {
        guard var transfer = inboundFiles[id], let bytes = Data(base64Encoded: data) else { return }
        transfer.chunks[seq] = bytes
        inboundFiles[id] = transfer
        if transfer.expectedChunks > 0 {
            activeTransferProgress = min(0.98, Double(transfer.chunks.count) / Double(transfer.expectedChunks))
        }
    }

    func receiveFileEnd(id: String) {
        guard let transfer = inboundFiles.removeValue(forKey: id) else { return }
        var combined = Data()
        combined.reserveCapacity(transfer.expectedSize)
        for seq in 0..<transfer.expectedChunks {
            guard let part = transfer.chunks[seq] else {
                sendFileAck(id: id, ok: false, error: "missing chunk \(seq)")
                showTemporaryStatus("Failed receiving \(transfer.name)")
                return
            }
            combined.append(part)
        }
        if !transfer.expectedSha256.isEmpty {
            let actual = AndroidLinkProtocol.sha256Hex(combined)
            guard actual == transfer.expectedSha256 else {
                sendFileAck(id: id, ok: false, error: "checksum mismatch")
                showTemporaryStatus("Checksum mismatch for \(transfer.name)")
                return
            }
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("coucou-phone-rx-\(id)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let tmpFile = tmpDir.appendingPathComponent(transfer.name)
        do {
            try combined.write(to: tmpFile, options: .atomic)
            let added = FileShelfStore.shared.addFiles([tmpFile])
            try? FileManager.default.removeItem(at: tmpDir)
            sendFileAck(id: id, ok: true, error: nil)
            SoundEngine.shared.play("approve")
            showTemporaryStatus("Received \(transfer.name) → Files & Shelf ✓")
            if let item = added.first {
                PhoneFileNotifier.shared.notify(item: item, device: transfer.device)
            }
        } catch {
            sendFileAck(id: id, ok: false, error: error.localizedDescription)
            showTemporaryStatus("Could not save \(transfer.name)")
        }
    }

    func receiveFileAck(id: String, ok: Bool, error: String?) {
        if !ok, let error, !error.isEmpty {
            showTemporaryStatus("Phone transfer failed: \(error)")
        }
    }

    private func sendFileAck(id: String, ok: Bool, error: String?) {
        var payload: [String: Any] = ["type": "fileAck", "id": id, "ok": ok]
        if let error { payload["error"] = error }
        AndroidLinkService.shared.sendFileLine(payload)
    }

    private func showTemporaryStatus(_ text: String) {
        activeTransferText = text
        activeTransferProgress = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            if self?.activeTransferText == text {
                self?.activeTransferText = nil
            }
        }
    }

    // MARK: - Phone Screen Monitor & Remote Touch/Keyboard

    func startScreenMirror(maxWidth: Int = 440, quality: Int = 55, fps: Int = 10) {
        guard canMonitorScreen else { return }
        screenError = nil
        AndroidLinkService.shared.sendScreenLine([
            "type": "screenControl",
            "action": "start",
            "maxWidth": maxWidth,
            "quality": quality,
            "fps": fps,
        ])
    }

    func stopScreenMirror() {
        screenActive = false
        approxFps = 0
        AndroidLinkService.shared.sendScreenLine([
            "type": "screenControl",
            "action": "stop",
        ])
    }

    func receiveScreenState(active: Bool, width: Int, height: Int, controlReady: Bool, error: String?) {
        screenActive = active
        if width > 0 { screenWidth = width }
        if height > 0 { screenHeight = height }
        self.controlReady = controlReady
        screenError = error
        if !active {
            approxFps = 0
        }
    }

    func receiveScreenFrame(seq: Int, width: Int, height: Int, data: String) {
        guard let bytes = Data(base64Encoded: data), let img = NSImage(data: bytes) else { return }
        screenActive = true
        screenWidth = width
        screenHeight = height
        latestFrame = img
        let now = Date()
        frameTimestamps.append(now)
        frameTimestamps.removeAll { now.timeIntervalSince($0) > 1.0 }
        approxFps = frameTimestamps.count
    }

    func sendTap(normX: Double, normY: Double) {
        guard canMonitorScreen else { return }
        AndroidLinkService.shared.sendScreenLine([
            "type": "screenInput",
            "kind": "tap",
            "x": clamp01(normX),
            "y": clamp01(normY),
        ])
    }

    func sendSwipe(x1: Double, y1: Double, x2: Double, y2: Double, durationMs: Int = 220) {
        guard canMonitorScreen else { return }
        AndroidLinkService.shared.sendScreenLine([
            "type": "screenInput",
            "kind": "swipe",
            "x": clamp01(x1),
            "y": clamp01(y1),
            "x2": clamp01(x2),
            "y2": clamp01(y2),
            "durationMs": min(1500, max(50, durationMs)),
        ])
    }

    func sendTextInput(_ text: String) {
        guard canMonitorScreen, !text.isEmpty else { return }
        AndroidLinkService.shared.sendScreenLine([
            "type": "screenInput",
            "kind": "text",
            "text": AndroidLinkProtocol.clip(text, 500),
        ])
    }

    func sendNavKey(_ key: String) {
        guard canMonitorScreen else { return }
        AndroidLinkService.shared.sendScreenLine([
            "type": "screenInput",
            "kind": "key",
            "key": key,
        ])
    }

    private func clamp01(_ v: Double) -> Double {
        min(1.0, max(0.0, v))
    }
}
#endif
