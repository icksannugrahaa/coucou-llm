#if !APPSTORE
import AppKit
import SwiftUI

struct PhoneIslandView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case notifications
        case screen

        var id: String { rawValue }
    }

    @ObservedObject var state: AppState
    @ObservedObject private var phone = PhoneBridgeStore.shared
    @ObservedObject private var link = AndroidLinkService.shared
    @State private var activeTab: Tab = .notifications
    @State private var replyingId: String? = nil
    @State private var replyDraft = ""
    @FocusState private var replyFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerRow

            if !phone.isConnected {
                disconnectedCard
            } else {
                switch activeTab {
                case .notifications:
                    notificationsTab
                case .screen:
                    screenTab
                }
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func focusPanel() {
        NSApp.windows.first(where: { $0 is IslandPanel })?.makeKey()
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Circle()
                    .fill(phone.isConnected ? Color(hex: "#34D399") : Color(hex: "#6B7280"))
                    .frame(width: 7, height: 7)
                Text(phone.isConnected ? phone.primaryDeviceName : "Android Phone")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(hex: "#F5F6F8"))
                    .lineLimit(1)
            }

            if phone.isConnected {
                HStack(spacing: 2) {
                    tabPill("Notifications (\(phone.notifications.count))", selected: activeTab == .notifications) {
                        activeTab = .notifications
                    }
                    tabPill("Screen", selected: activeTab == .screen) {
                        activeTab = .screen
                    }
                }
                .padding(2)
                .background(Color.white.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 7))
            }

            Spacer(minLength: 4)

            if phone.isConnected && activeTab == .notifications && !phone.notifications.isEmpty {
                Button("Clear") { phone.clearNotifications() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: "#9AA0AA"))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(Color.white.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }

            Button {
                NotificationCenter.default.post(name: .openFullSettings, object: nil)
            } label: {
                Image(systemName: "qrcode")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: "#C5CAD3"))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("Android Link pairing & settings")
        }
    }

    private func tabPill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Color(hex: "#F5F6F8") : Color(hex: "#9AA0AA"))
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(selected ? Color.white.opacity(0.16) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Disconnected State (with inline Pairing QR)

    private var disconnectedCard: some View {
        let pairURL = link.running ? link.pairingLink() : nil
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: link.running ? "qrcode" : "iphone.slash")
                        .font(.system(size: 16))
                        .foregroundStyle(Color(hex: "#60A5FA"))
                    Text(link.running ? "Scan QR from Coucou Android" : "Android Link is turned off")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                }

                if let err = link.error, !err.isEmpty {
                    Text(err)
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#F87171"))
                } else {
                    Text(link.running
                         ? "Listening on LAN port \(link.port). Open Coucou on Android (same Wi-Fi) and scan this QR code to pair."
                         : "Enable Android Link to sync Copies, Files & Shelf, Notifications, and Phone Screen over local Wi-Fi.")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#8E939C"))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                HStack(spacing: 8) {
                    if !link.running {
                        Button {
                            link.setEnabled(true)
                        } label: {
                            Text("Enable Android Link")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(hex: "#0B0C0E"))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color(hex: "#60A5FA"))
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                    } else if let pairURL {
                        Button {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(pairURL, forType: .string)
                            pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                            pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
                        } label: {
                            Label("Copy Link", systemImage: "doc.on.doc")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color(hex: "#F5F6F8"))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5.5)
                                .background(Color.white.opacity(0.10))
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        NotificationCenter.default.post(name: .openFullSettings, object: nil)
                    } label: {
                        Text("Settings")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color(hex: "#C5CAD3"))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(Color.white.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if let pairURL, let qr = AndroidLinkQR.image(for: pairURL, side: 170) {
                Image(nsImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 168, height: 168)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(0.035))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.08), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Tab 1: Mirrored Notifications

    private var notificationsTab: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !phone.canMirrorNotifications {
                Text("Notification mirroring is off or your Android Coucou version does not advertise the notifications capability yet.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: "#8E939C"))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if phone.notifications.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bell.badge")
                        .font(.system(size: 22))
                        .foregroundStyle(Color(hex: "#60A5FA").opacity(0.85))
                    Text("No phone notifications yet")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(hex: "#D5D7DB"))
                    Text("Choose Selected Apps in Coucou Android → Sync Hub → Notifications to mirror them here.")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#8E939C"))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 5) {
                        ForEach(phone.notifications) { item in
                            notificationRow(item)
                        }
                    }
                }
            }

            // Bottom Mac → Phone controls
            HStack(spacing: 10) {
                Toggle("Mac → Phone", isOn: $phone.forwardMacToPhone)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: "#C5CAD3"))

                Toggle("macOS Banners (Beta)", isOn: $phone.forwardMacBannersExperimental)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: "#C5CAD3"))
                    .disabled(!phone.forwardMacToPhone)
                    .help("Experimental: reads macOS NotificationCenter banners via Accessibility and forwards them to Android")

                if phone.forwardMacBannersExperimental && phone.forwardMacToPhone {
                    TextField("Filter apps (e.g. Slack, Mail)", text: $phone.macBannerAppFilter)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.07))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .simultaneousGesture(TapGesture().onEnded { focusPanel() })
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
    }

    private func notificationRow(_ item: PhoneMirroredNotification) -> some View {
        let isReplying = replyingId == item.id
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.app)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color(hex: "#60A5FA"))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color(hex: "#60A5FA").opacity(0.14))
                            .clipShape(Capsule())
                        if !item.title.isEmpty {
                            Text(item.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(hex: "#F5F6F8"))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(item.date, style: .relative)
                            .font(.system(size: 9))
                            .foregroundStyle(Color(hex: "#6B7280"))
                    }
                    if !item.text.isEmpty {
                        Text(item.text)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(hex: "#C5CAD3"))
                            .lineLimit(2)
                    }
                }

                HStack(spacing: 4) {
                    if item.canReply {
                        Button {
                            if isReplying {
                                replyingId = nil
                            } else {
                                replyingId = item.id
                                replyDraft = ""
                                focusPanel()
                                DispatchQueue.main.async {
                                    focusPanel()
                                    replyFocused = true
                                }
                            }
                        } label: {
                            Image(systemName: "arrowshape.turn.up.left")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color(hex: "#60A5FA"))
                                .frame(width: 24, height: 24)
                                .background(Color.white.opacity(0.07))
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .help("Reply on phone")
                    }

                    Button {
                        phone.dismissOnPhone(id: item.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(hex: "#9AA0AA"))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss on Mac and Android")
                }
            }

            if isReplying {
                HStack(spacing: 6) {
                    TextField("Reply to \(item.title.isEmpty ? item.app : item.title)…", text: $replyDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                        .focused($replyFocused)
                        .writingToolsBehavior(.disabled)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .onSubmit { sendReply(for: item) }
                    Button("Send") { sendReply(for: item) }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(hex: "#0B0C0E"))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color(hex: "#34D399"))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .disabled(replyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.045))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.08), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func sendReply(for item: PhoneMirroredNotification) {
        let txt = replyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !txt.isEmpty else { return }
        phone.replyOnPhone(id: item.id, text: txt)
        replyDraft = ""
        replyingId = nil
    }

    // MARK: - Tab 2: Phone Screen Monitor

    private var screenTab: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text("PHONE SCREEN MONITOR")
                    .font(.system(size: 9.5, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(Color(hex: "#8E939C"))

                Text(phone.screenActive ? "Streaming live · \(phone.approxFps) fps" : "Ready to mirror \(phone.primaryDeviceName)")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color(hex: "#F5F6F8"))

                Text(phone.controlReady
                     ? "Remote Touch & Keyboard control is enabled on your phone."
                     : "Enable Coucou Remote Control (Accessibility) on Android to tap, swipe, and type from Mac.")
                    .font(.system(size: 10))
                    .foregroundStyle(phone.controlReady ? Color(hex: "#34D399") : Color(hex: "#9AA0AA"))
                    .fixedSize(horizontal: false, vertical: true)

                if let err = phone.screenError, !err.isEmpty {
                    Text(err)
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#F87171"))
                }

                Spacer(minLength: 4)

                HStack(spacing: 8) {
                    Button {
                        if phone.screenActive {
                            phone.stopScreenMirror()
                        } else {
                            phone.startScreenMirror()
                            PhoneScreenWindowController.shared.show()
                        }
                    } label: {
                        Label(phone.screenActive ? "Stop Mirror" : "Start Mirror", systemImage: phone.screenActive ? "stop.fill" : "play.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(hex: "#0B0C0E"))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(phone.screenActive ? Color(hex: "#F87171") : Color(hex: "#60A5FA"))
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .disabled(!phone.canMonitorScreen)

                    Button {
                        PhoneScreenWindowController.shared.show()
                    } label: {
                        Label("Interactive Window", systemImage: "macwindow")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color(hex: "#F5F6F8"))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.10))
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .disabled(!phone.canMonitorScreen)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            // Mini live preview (click to pop out)
            Button {
                PhoneScreenWindowController.shared.show()
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.black)
                    if let frame = phone.latestFrame {
                        Image(nsImage: frame)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .padding(3)
                    } else {
                        VStack(spacing: 5) {
                            Image(systemName: "iphone")
                                .font(.system(size: 26))
                                .foregroundStyle(Color(hex: "#6B7280"))
                            Text("Preview")
                                .font(.system(size: 9.5))
                                .foregroundStyle(Color(hex: "#6B7280"))
                        }
                    }
                }
                .frame(width: 118, height: 215)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(phone.screenActive ? Color(hex: "#34D399").opacity(0.55) : Color.white.opacity(0.10), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help("Click to open resizable interactive phone window")
        }
        .padding(10)
        .background(Color.white.opacity(0.04))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.08), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
#endif
