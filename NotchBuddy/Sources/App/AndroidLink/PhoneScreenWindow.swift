#if !APPSTORE
import AppKit
import SwiftUI

@MainActor
final class PhoneScreenWindowController: NSWindowController, NSWindowDelegate {
    static let shared = PhoneScreenWindowController()

    private var keyMonitor: Any?
    private var scrollMonitor: Any?

    private init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 200, y: 120, width: 340, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "Android Screen Mirror"
        panel.isFloatingPanel = false
        panel.level = .floating
        panel.minSize = NSSize(width: 240, height: 480)
        panel.backgroundColor = NSColor(red: 0.05, green: 0.06, blue: 0.07, alpha: 1)
        panel.titlebarAppearsTransparent = true
        panel.collectionBehavior = [.moveToActiveSpace]
        super.init(window: panel)
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: PhoneScreenWindowView())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show() {
        guard let window else { return }
        if !PhoneBridgeStore.shared.screenActive && PhoneBridgeStore.shared.canMonitorScreen {
            PhoneBridgeStore.shared.startScreenMirror()
        }
        window.title = "\(PhoneBridgeStore.shared.primaryDeviceName) — Screen Monitor"
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        installInputMonitors()
    }

    func windowWillClose(_ notification: Notification) {
        removeInputMonitors()
        if PhoneBridgeStore.shared.screenActive {
            PhoneBridgeStore.shared.stopScreenMirror()
        }
    }

    private func installInputMonitors() {
        removeInputMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let win = self.window, win.isKeyWindow else { return event }
            // Do not intercept if user is typing into an inline TextField
            if win.firstResponder is NSText { return event }
            let mods = event.modifierFlags.intersection([.command, .control, .option])
            if mods == .command {
                if event.keyCode == 9 { // ⌘V pastes clipboard text into phone
                    if let s = NSPasteboard.general.string(forType: .string), !s.isEmpty {
                        PhoneBridgeStore.shared.sendTextInput(s)
                    }
                    return nil
                }
                return event
            }
            if !mods.isEmpty { return event }
            switch event.keyCode {
            case 36, 76: // Return / Enter
                PhoneBridgeStore.shared.sendNavKey("enter")
                return nil
            case 51: // Backspace
                PhoneBridgeStore.shared.sendNavKey("backspace")
                return nil
            case 53: // Escape -> Android Back
                PhoneBridgeStore.shared.sendNavKey("back")
                return nil
            default:
                if let chars = event.characters, !chars.isEmpty,
                   chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                    PhoneBridgeStore.shared.sendTextInput(chars)
                    return nil
                }
            }
            return event
        }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let win = self.window, event.window === win else { return event }
            let dy = event.scrollingDeltaY
            if abs(dy) < 4 { return event }
            let down = dy > 0
            let y1 = down ? 0.35 : 0.65
            let y2 = down ? 0.65 : 0.35
            PhoneBridgeStore.shared.sendSwipe(x1: 0.5, y1: y1, x2: 0.5, y2: y2, durationMs: 160)
            return nil
        }
    }

    private func removeInputMonitors() {
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        if let m = scrollMonitor { NSEvent.removeMonitor(m); scrollMonitor = nil }
    }
}

private struct PhoneScreenWindowView: View {
    @ObservedObject private var phone = PhoneBridgeStore.shared
    @State private var dragStart: CGPoint? = nil
    @State private var dragStartTime: Date? = nil
    @State private var quickText = ""

    var body: some View {
        VStack(spacing: 0) {
            // Status strip
            HStack(spacing: 8) {
                Circle()
                    .fill(phone.screenActive ? Color(hex: "#34D399") : Color(hex: "#FBBF24"))
                    .frame(width: 7, height: 7)
                Text(phone.screenActive ? "\(phone.primaryDeviceName) · \(phone.approxFps) fps" : "Waiting for phone stream…")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(hex: "#F5F6F8"))
                Spacer()
                Text(phone.controlReady ? "Touch + Keys" : "View Only")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(phone.controlReady ? Color(hex: "#34D399") : Color(hex: "#FBBF24"))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((phone.controlReady ? Color(hex: "#34D399") : Color(hex: "#FBBF24")).opacity(0.14))
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.5))

            // Interactive phone screen canvas
            GeometryReader { geo in
                ZStack {
                    Color.black
                    if let frame = phone.latestFrame {
                        let aspect = frame.size.height > 0 ? frame.size.width / frame.size.height : 9.0 / 19.5
                        let fitted = Self.fitSize(container: geo.size, aspect: aspect)
                        Image(nsImage: frame)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: fitted.width, height: fitted.height)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        if dragStart == nil {
                                            dragStart = value.startLocation
                                            dragStartTime = Date()
                                        }
                                    }
                                    .onEnded { value in
                                        let start = dragStart ?? value.startLocation
                                        let elapsedMs = Int((Date().timeIntervalSince(dragStartTime ?? Date())) * 1000)
                                        dragStart = nil
                                        dragStartTime = nil
                                        guard fitted.width > 0, fitted.height > 0 else { return }
                                        let x1 = Double(start.x / fitted.width)
                                        let y1 = Double(start.y / fitted.height)
                                        let x2 = Double(value.location.x / fitted.width)
                                        let y2 = Double(value.location.y / fitted.height)
                                        let dist = hypot(value.location.x - start.x, value.location.y - start.y)
                                        if dist < 8 {
                                            if elapsedMs >= 450 {
                                                phone.sendSwipe(x1: x1, y1: y1, x2: x1, y2: y1, durationMs: min(1200, elapsedMs))
                                            } else {
                                                phone.sendTap(normX: x1, normY: y1)
                                            }
                                        } else {
                                            phone.sendSwipe(x1: x1, y1: y1, x2: x2, y2: y2, durationMs: min(900, max(120, elapsedMs)))
                                        }
                                    }
                            )
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "iphone.radiowaves.left.and.right")
                                .font(.system(size: 32))
                                .foregroundStyle(Color(hex: "#60A5FA"))
                            Text(phone.screenError ?? "Tap Allow on your Android phone to start screen sharing.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color(hex: "#9AA0AA"))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                            if phone.canMonitorScreen {
                                Button("Request Screen Share") {
                                    phone.startScreenMirror()
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Quick keyboard bar + Android nav buttons
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    TextField("Type text to send to phone (or just type anywhere)…", text: $quickText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .onSubmit {
                            guard !quickText.isEmpty else { return }
                            phone.sendTextInput(quickText)
                            quickText = ""
                        }
                    Button("Send") {
                        guard !quickText.isEmpty else { return }
                        phone.sendTextInput(quickText)
                        quickText = ""
                    }
                    .disabled(quickText.isEmpty)
                }

                HStack(spacing: 10) {
                    navButton("chevron.left", label: "Back") { phone.sendNavKey("back") }
                    navButton("circle", label: "Home") { phone.sendNavKey("home") }
                    navButton("square.on.square", label: "Recents") { phone.sendNavKey("recents") }
                    Spacer()
                    Button(phone.screenActive ? "Stop" : "Start") {
                        if phone.screenActive { phone.stopScreenMirror() } else { phone.startScreenMirror() }
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                }
            }
            .padding(10)
            .background(Color(hex: "#0E0F12"))
        }
        .background(Color.black)
    }

    private func navButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
                Text(label).font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(Color(hex: "#E2E8F0"))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private static func fitSize(container: CGSize, aspect: CGFloat) -> CGSize {
        guard container.width > 0, container.height > 0, aspect > 0 else { return container }
        let containerAspect = container.width / container.height
        if containerAspect > aspect {
            return CGSize(width: container.height * aspect, height: container.height)
        } else {
            return CGSize(width: container.width, height: container.width / aspect)
        }
    }
}
#endif
