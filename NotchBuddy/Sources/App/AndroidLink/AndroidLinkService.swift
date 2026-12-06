import AppKit
import Combine
import Foundation

// MARK: - Android link: the bridge to the island (GitHub build)
//
// Lets Coucou for Android pair with this Mac (docs/ANDROID_LINK.md, protocol v1), the same way it
// pairs with a PC. Off by default and opt-in in Settings → Android phone. While it is off nothing
// listens, nothing is announced on the network and no timer runs. While it is on, the work is event
// driven: AppState changes (debounced) are published to the hub, and phones' lines are handled as
// they arrive. No polling anywhere.
//
// The island keeps owning the sessions and the pending request. A phone's decision goes through
// `AndroidLinkHub.decide`, which applies it only if its fingerprint is the request still pending, and
// then `AndroidLinkAppHost` answers the waiting nb-hook through `HookServer.sendApprovalDecision`,
// the very path a click on the Mac's own card takes, so that card keeps working all along.
//
// Compiled out of the App Store build: the sandbox has no server entitlement, and that build has its
// own iPhone link.

#if !APPSTORE

// MARK: Switches

/// The switches in Settings → Android phone, read again for every connection.
final class AndroidLinkDefaultsFeatures: AndroidLinkFeatures, @unchecked Sendable {
    static let detailsKey = "androidLinkDetails"
    static let answersKey = "androidLinkAnswers"
    static let usageKey = "androidLinkUsage"
    static let clipboardKey = "androidLinkClipboard"
    static let filesKey = "androidLinkFiles"
    static let notificationsKey = "androidLinkNotifications"
    static let screenKey = "androidLinkScreen"

    private static func boolDefaultTrue(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    func details() -> Bool { UserDefaults.standard.bool(forKey: Self.detailsKey) }
    func answers() -> Bool { UserDefaults.standard.bool(forKey: Self.answersKey) }
    func usage() -> Bool { UserDefaults.standard.bool(forKey: Self.usageKey) }
    func clipboard() -> Bool { Self.boolDefaultTrue(Self.clipboardKey) }
    func files() -> Bool { Self.boolDefaultTrue(Self.filesKey) }
    func notifications() -> Bool { Self.boolDefaultTrue(Self.notificationsKey) }
    func screen() -> Bool { Self.boolDefaultTrue(Self.screenKey) }
}

// MARK: Host

/// Applies a phone's decision as a click on the Mac's own card would.
final class AndroidLinkAppHost: AndroidLinkHost, @unchecked Sendable {
    func decide(requestId: String, allow: Bool) {
        Task { @MainActor in
            // Checked again on the main actor, right before answering the hook: the request must
            // still be the one on the card.
            guard let pending = AppState.shared.pendingApproval, pending.id.uuidString == requestId else {
                AndroidLinkService.log("decision arrived after the request was resolved, ignored")
                return
            }
            AndroidLinkService.log("\(allow ? "allowed" : "denied") from the Android phone: \(pending.tool)")
            HookServer.shared.sendApprovalDecision(allow ? "allow" : "deny", for: pending.id)
        }
    }

    func answer(requestId: String, picks: [[String]]) {
        Task { @MainActor in
            guard let entry = AppState.shared.waitingQuestions.first(where: { $0.id.uuidString == requestId }) else {
                AndroidLinkService.log("answer for a question no longer waiting, ignored")
                return
            }
            // Never what was picked.
            AndroidLinkService.log("answered a question from the Android phone")
            HookServer.shared.sendQuestionAnswers(
                AskQuestion.buildAnswers(questions: entry.question.questions, selections: picks), for: entry.id)
        }
    }

    func onClientChange(connectedCount: Int, devices: [String], caps: AndroidLinkCaps) {
        Task { @MainActor in
            let wasConnected = PhoneBridgeStore.shared.isConnected
            PhoneBridgeStore.shared.updateClients(count: connectedCount, devices: devices, caps: caps)
            if connectedCount > 0 && caps.clipboard && !wasConnected {
                // Push existing Mac Copies backlog (pinned + latest recent) silently so both devices start in sync.
                ClipKeeper.shared.syncSnapshotToPhone()
            }
        }
    }

    func onClipSync(device: String, id: String, text: String, app: String?, pinned: Bool, ts: UInt64) {
        Task { @MainActor in
            let date = ts > 0 ? Date(timeIntervalSince1970: TimeInterval(ts) / 1000.0) : Date()
            let source = app.flatMap { $0.isEmpty ? nil : $0 } ?? "📱 \(device)"
            ClipKeeper.shared.receiveRemoteClip(text: text, sourceApp: source, pinned: pinned, date: date)
        }
    }

    func onClipPin(id: String, text: String, pinned: Bool) {
        Task { @MainActor in
            ClipKeeper.shared.receiveRemotePin(text: text, pinned: pinned)
        }
    }

    func onClipRemove(id: String, text: String) {
        Task { @MainActor in
            ClipKeeper.shared.receiveRemoteRemove(text: text)
        }
    }

    func onFileStart(device: String, id: String, name: String, size: Int, mime: String, sha256: String, chunks: Int) {
        Task { @MainActor in
            PhoneBridgeStore.shared.receiveFileStart(device: device, id: id, name: name, size: size, mime: mime, sha256: sha256, chunks: chunks)
        }
    }

    func onFileChunk(id: String, seq: Int, data: String) {
        Task { @MainActor in
            PhoneBridgeStore.shared.receiveFileChunk(id: id, seq: seq, data: data)
        }
    }

    func onFileEnd(id: String) {
        Task { @MainActor in
            PhoneBridgeStore.shared.receiveFileEnd(id: id)
        }
    }

    func onFileAck(id: String, ok: Bool, error: String?) {
        Task { @MainActor in
            PhoneBridgeStore.shared.receiveFileAck(id: id, ok: ok, error: error)
        }
    }

    func onPhoneNotif(device: String, id: String, pkg: String, app: String, title: String, text: String, ts: UInt64, canReply: Bool) {
        Task { @MainActor in
            PhoneBridgeStore.shared.receivePhoneNotification(
                device: device, id: id, pkg: pkg, app: app, title: title, text: text, ts: ts, canReply: canReply
            )
        }
    }

    func onPhoneNotifRemoved(id: String) {
        Task { @MainActor in
            PhoneBridgeStore.shared.removePhoneNotification(id: id)
        }
    }

    func onScreenState(device: String, active: Bool, width: Int, height: Int, controlReady: Bool, error: String?) {
        Task { @MainActor in
            PhoneBridgeStore.shared.receiveScreenState(active: active, width: width, height: height, controlReady: controlReady, error: error)
        }
    }

    func onScreenFrame(seq: Int, width: Int, height: Int, data: String) {
        Task { @MainActor in
            PhoneBridgeStore.shared.receiveScreenFrame(seq: seq, width: width, height: height, data: data)
        }
    }
}

// MARK: Service

@MainActor
final class AndroidLinkService: ObservableObject {
    static let shared = AndroidLinkService()
    static let enabledKey = "androidLinkEnabled"

    @Published private(set) var running = false
    @Published private(set) var port: UInt16 = 0
    @Published private(set) var error: String?

    private var hub: AndroidLinkHub?
    private var server: AndroidLinkServer?
    private var identity: AndroidLinkIdentity?
    private var cancellable: AnyCancellable?
    private let store = AndroidLinkKeychainStore()

    nonisolated static func log(_ message: String) {
        appendAppLog("AndroidLink.log", message)
    }

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// At launch: starts only if the user turned it on.
    func startIfEnabled() {
        if Self.isEnabled { start() }
    }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { start() } else { stop() }
    }

    // MARK: Start and stop

    private func start() {
        guard server == nil else { return }
        guard let identity = AndroidLinkIdentity.loadOrCreate(store: store),
              let token = AndroidLinkIdentity.token(store: store) else {
            fail("no secure storage for the certificate or the pairing code")
            return
        }
        guard let secIdentity = AndroidLinkSecIdentity.make(for: identity) else {
            fail("the certificate could not be loaded")
            return
        }
        let hub = AndroidLinkHub(host: AndroidLinkAppHost())
        let server = AndroidLinkServer(hub: hub, features: AndroidLinkDefaultsFeatures(),
                                       name: AndroidLinkProtocol.computerName(), token: token)
        server.onState = { [weak self] state in
            Task { @MainActor in self?.serverState(state) }
        }
        self.hub = hub
        self.server = server
        self.identity = identity
        error = nil
        server.start(identity: secIdentity, txt: AndroidLinkProtocol.txtRecord(fingerprint: identity.fingerprint) ?? [:])
        observe()
        Self.log("starting")
    }

    private func stop() {
        cancellable = nil
        server?.stop()
        server = nil
        hub = nil
        identity = nil
        AndroidLinkSecIdentity.remove()
        running = false
        port = 0
        error = nil
        Self.log("stopped")
    }

    private func fail(_ message: String) {
        error = message
        running = false
        Self.log("could not start: \(message)")
    }

    private func serverState(_ state: AndroidLinkServer.State) {
        guard server != nil else { return }
        switch state {
        case .ready(let p):
            port = p
            running = true
            error = nil
            Self.log("listening on port \(p)")
            publish()
        case .failed(let message):
            // Nothing is left half running: the listener is gone, so is everything else.
            stop()
            fail(message)
        }
    }

    // MARK: Pairing

    /// The pairing link for this Mac, or nil while the link is not running.
    func pairingLink() -> String? {
        guard running, let identity, let server, let host = AndroidLinkNetwork.lanAddress() else { return nil }
        return AndroidLinkProtocol.pairingLink(host: host, port: port, fingerprint: identity.fingerprint,
                                               token: server.currentToken, name: AndroidLinkProtocol.computerName())
    }

    /// A new pairing code: the phone that held the old one is locked out and disconnected.
    func pairAgain() {
        guard let server, let hub, let token = AndroidLinkIdentity.newToken(store: store) else { return }
        server.replaceToken(token)
        hub.kickAll(code: "auth", message: "unpaired")
        Self.log("paired again")
    }

    /// A switch changed: phones reconnect once, to be told what is offered now.
    func switchesChanged() {
        hub?.kickAll(code: "closed", message: "settings changed")
    }

    // MARK: Cross-device sends (Mac → Android)

    func sendClipboardSync(id: String, text: String, app: String?, pinned: Bool, ts: UInt64, silent: Bool = false) {
        hub?.sendClipboardSync(id: id, text: text, app: app, pinned: pinned, ts: ts, silent: silent)
    }

    func sendClipboardPin(id: String, text: String, pinned: Bool) {
        hub?.sendClipboardPin(id: id, text: text, pinned: pinned)
    }

    func sendClipboardRemove(id: String, text: String) {
        hub?.sendClipboardRemove(id: id, text: text)
    }

    func sendFileLine(_ payload: [String: Any]) {
        hub?.sendFileLine(payload)
    }

    func sendNotificationLine(_ payload: [String: Any]) {
        hub?.sendNotificationLine(payload)
    }

    func sendScreenLine(_ payload: [String: Any]) {
        hub?.sendScreenLine(payload)
    }

    // MARK: From the island to the phones

    /// Event driven: the island's state changes, debounced, are published. Nothing else wakes this up.
    private func observe() {
        let s = AppState.shared
        let sources: [AnyPublisher<Void, Never>] = [
            s.$tasks.map { _ in () }.eraseToAnyPublisher(),
            s.$pendingApproval.map { _ in () }.eraseToAnyPublisher(),
            s.$waitingQuestions.map { _ in () }.eraseToAnyPublisher(),
            s.$claudePlanUsage.map { _ in () }.eraseToAnyPublisher(),
            s.$codexPlanUsage.map { _ in () }.eraseToAnyPublisher(),
        ]
        // @Published sends before the property changes: the debounce lets the value settle, and it is read back.
        cancellable = Publishers.MergeMany(sources)
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] in
                MainActor.assumeIsolated { self?.publish() }
            }
    }

    private func publish() {
        guard let hub else { return }
        let state = AppState.shared
        let now = AndroidLinkProtocol.nowMs()
        // The demo is not real: nothing of it leaves the Mac.
        let demo = DemoEngine.shared.isActive
        let sessions = demo ? [] : Self.sessions(from: state.tasks)
        let approval = demo ? nil : state.pendingApproval.flatMap(Self.approval(from:))
        hub.publish(sessions: sessions, approval: approval, now: now)
        hub.publishQuestion(demo ? nil : Self.question(from: state.waitingQuestions), now: now)
        hub.publishUsage(Self.usage(claude: state.claudePlanUsage, codex: state.codexPlanUsage))
    }

    // MARK: Mapping (AppState → the phone's picture)

    /// One session per agent pill, as the iPhone gets them: services (Stripe, GitHub…) and chat providers are not sessions.
    static func sessions(from tasks: [AgentTask]) -> [AndroidSessionIn] {
        tasks.filter { $0.source != .n8n && PillCatalog.isSession($0.id) }
            .map { task in
                let current = task.steps.indices.contains(task.stepIndex) ? task.steps[task.stepIndex] : (task.steps.last ?? "")
                return AndroidSessionIn(
                    pillId: task.id, agent: task.name, state: task.state.rawValue, statusText: current,
                    stepIndex: task.stepIndex, stepCount: task.steps.count,
                    steps: task.steps, finalLine: task.finalLine, project: task.sessionCwd, color: task.color)
            }
    }

    /// The request on the card. Its queue id is the request id, so asking for the same command twice
    /// gives two different fingerprints, and a late decision for the first can never answer the second.
    static func approval(from info: ApprovalInfo) -> AndroidApprovalIn? {
        guard !info.isPretend else { return nil }
        return AndroidApprovalIn(requestId: info.id.uuidString, sessionId: info.sessionId, pillId: info.pillId,
                                 tool: info.tool, command: info.command)
    }

    /// The first waiting question that fits what a phone can show whole; the others stay on the Mac.
    static func question(from waiting: [QueuedQuestion]) -> AndroidQuestionIn? {
        for entry in waiting {
            let items = entry.question.questions.map { item in
                AndroidQuestionItemIn(question: item.question,
                                      options: item.options.map { AndroidOptionIn(label: $0.label, description: $0.description) },
                                      multiSelect: item.multiSelect)
            }
            if AndroidLinkHub.fitsTheLimits(items) {
                return AndroidQuestionIn(requestId: entry.id.uuidString, sessionId: entry.sessionId, pillId: entry.displayPill, questions: items)
            }
        }
        return nil
    }

    static func usage(claude: PlanUsage?, codex: CodexPlanUsage?) -> AndroidUsageIn? {
        func ms(_ d: Date) -> UInt64 { UInt64(max(0, d.timeIntervalSince1970 * 1000)) }
        func window(_ w: PlanWindow?) -> AndroidUsageWindowIn? {
            w.map { AndroidUsageWindowIn(usedPct: $0.usedPct, resetsAt: ms($0.resetsAt)) }
        }
        let c = claude.map { AndroidUsagePlanIn(fiveHour: window($0.fiveHour), sevenDay: window($0.sevenDay), updatedAt: ms($0.updatedAt)) }
        let x = codex.map {
            AndroidUsagePlanIn(fiveHour: window($0.fiveHour), sevenDay: window($0.sevenDay), plan: $0.planType,
                               resetCredits: $0.resetCredits, updatedAt: ms($0.updatedAt))
        }
        return (c == nil && x == nil) ? nil : AndroidUsageIn(claude: c, codex: x)
    }
}

// MARK: Network

enum AndroidLinkNetwork {
    /// This Mac's address on the local Wi-Fi/Ethernet network.
    /// Prefers physical broadcast LAN interfaces (`en0`, `en*`) over VPN tunnels (`utun*`, e.g. WARP/Tailscale)
    /// so paired phones on the same Wi-Fi can reach this Mac even while a VPN is connected.
    static func lanAddress() -> String? {
        if let physical = physicalLanIPv4() { return physical }
        return defaultRouteIPv4()
    }

    private static func physicalLanIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var candidates: [(priority: Int, ip: String)] = []
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let iface = current.pointee
            let flags = Int32(iface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            let isPointToPoint = (flags & IFF_POINTOPOINT) != 0
            if isUp, !isLoopback, !isPointToPoint,
               let addr = iface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: iface.ifa_name)
                var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                let bytes = withUnsafeBytes(of: &sin.sin_addr) { Array($0) }
                // Exclude loopback (127/8) and link-local (169.254/16); require private LAN IPv4.
                let isPrivateLAN = bytes.count == 4
                    && AndroidLinkProtocol.isLocal(ipv4: bytes)
                    && bytes[0] != 127
                    && !(bytes[0] == 169 && bytes[1] == 254)
                if isPrivateLAN {
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    var addrCopy = sin.sin_addr
                    if inet_ntop(AF_INET, &addrCopy, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                        let ip = String(cString: buf)
                        let prio: Int
                        if name == "en0" { prio = 0 }
                        else if name.hasPrefix("en") { prio = 1 }
                        else if name.hasPrefix("bridge") { prio = 2 }
                        else { prio = 3 }
                        candidates.append((prio, ip))
                    }
                }
            }
            ptr = iface.ifa_next
        }
        return candidates.sorted { $0.priority < $1.priority }.first?.ip
    }

    private static func defaultRouteIPv4() -> String? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var remote = sockaddr_in()
        remote.sin_family = sa_family_t(AF_INET)
        remote.sin_port = UInt16(9).bigEndian
        guard inet_pton(AF_INET, "192.0.2.1", &remote.sin_addr) == 1 else { return nil }
        let connected = withUnsafePointer(to: &remote) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard named == 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var address = local.sin_addr
        guard inet_ntop(AF_INET, &address, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        let text = String(cString: buffer)
        return text == "0.0.0.0" ? nil : text
    }
}

#endif
