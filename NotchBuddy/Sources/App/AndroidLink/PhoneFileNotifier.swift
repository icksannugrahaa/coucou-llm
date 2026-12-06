#if !APPSTORE
import AppKit
import SwiftUI
import UserNotifications

/// Delivers an actionable macOS notification whenever a file arrives from a paired Android device.
/// Uses native `UNUserNotificationCenter` (with thumbnail + Open / Reveal in Finder / Copy actions)
/// and automatically falls back to a sleek non-activating Coucou toast banner in the top-right corner
/// if macOS notification permission is not yet granted or denied.
@MainActor
final class PhoneFileNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PhoneFileNotifier()

    private static let categoryID = "coucou.phone.file.received"
    private static let actionOpen = "coucou.phone.file.open"
    private static let actionReveal = "coucou.phone.file.reveal"
    private static let actionCopy = "coucou.phone.file.copy"

    private var configured = false
    private var toastPanel: NSPanel?
    private var dismissWorkItem: DispatchWorkItem?

    private override init() {
        super.init()
    }

    func prepare() {
        guard !configured else { return }
        configured = true
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil {
            center.delegate = self
        }
        Task {
            let openAction = UNNotificationAction(identifier: Self.actionOpen, title: "Open", options: [.foreground])
            let revealAction = UNNotificationAction(identifier: Self.actionReveal, title: "Show in Finder", options: [.foreground])
            let copyAction = UNNotificationAction(identifier: Self.actionCopy, title: "Copy File", options: [])
            let category = UNNotificationCategory(
                identifier: Self.categoryID,
                actions: [openAction, revealAction, copyAction],
                intentIdentifiers: [],
                options: []
            )
            var next = await center.notificationCategories()
            next.insert(category)
            center.setNotificationCategories(next)
        }
    }

    func notify(item: FileShelfItem, device: String) {
        prepare()
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                self.postSystemNotification(item: item, device: device)
            case .notDetermined:
                // Ask macOS permission for future banners, and show our Coucou banner immediately
                // so this incoming file is never missed.
                self.showFloatingBanner(item: item, device: device)
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            default:
                self.showFloatingBanner(item: item, device: device)
            }
        }
    }

    private func postSystemNotification(item: FileShelfItem, device: String) {
        let content = UNMutableNotificationContent()
        content.title = "File from \(device)"
        content.subtitle = item.name
        content.body = "\(item.formattedSize) · Saved to Files & Shelf"
        content.sound = .default
        content.categoryIdentifier = Self.categoryID
        content.userInfo = [
            "path": item.path,
            "isImage": item.isImage,
        ]

        // Attach a temporary copy for image preview (UNNotificationAttachment moves the file).
        if item.isImage {
            let ext = item.url.pathExtension.isEmpty ? "png" : item.url.pathExtension
            let attachURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("coucou-notif-\(UUID().uuidString).\(ext)")
            if (try? FileManager.default.copyItem(at: item.url, to: attachURL)) != nil,
               let attachment = try? UNNotificationAttachment(identifier: "thumb", url: attachURL, options: nil) {
                content.attachments = [attachment]
            }
        }

        let req = UNNotificationRequest(
            identifier: "coucou-phone-file-\(item.id.uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req) { error in
            if error != nil {
                Task { @MainActor in
                    self.showFloatingBanner(item: item, device: device)
                }
            }
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let path = info["path"] as? String
        let isImage = info["isImage"] as? Bool ?? false
        let actionId = response.actionIdentifier

        Task { @MainActor in
            guard let path else {
                NotificationCenter.default.post(name: .hookExpand, object: IslandView.upload)
                return
            }
            let url = URL(fileURLWithPath: path)
            switch actionId {
            case Self.actionOpen:
                NSWorkspace.shared.open(url)
            case Self.actionReveal:
                NSWorkspace.shared.activateFileViewerSelecting([url])
            case Self.actionCopy:
                Self.copyFileURLToClipboard(url: url, isImage: isImage)
            default:
                NotificationCenter.default.post(name: .hookExpand, object: IslandView.upload)
            }
        }
        completionHandler()
    }

    private static func copyFileURLToClipboard(url: URL, isImage: Bool) {
        let board = NSPasteboard.general
        board.clearContents()
        var objects: [NSPasteboardWriting] = [url as NSURL]
        if isImage, let img = NSImage(contentsOf: url) {
            objects.append(img)
        }
        board.writeObjects(objects)
    }

    // MARK: - Floating Toast Fallback (top-right, non-activating, draggable to Finder)

    func showFloatingBanner(item: FileShelfItem, device: String) {
        dismissFloatingBanner()

        let width: CGFloat = 340
        let height: CGFloat = 86
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let frame = NSRect(
            x: visible.maxX - width - 16,
            y: visible.maxY - height - 12,
            width: width,
            height: height
        )

        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let view = PhoneIncomingFileBannerView(
            item: item,
            device: device,
            onOpen: { [weak self] in
                NSWorkspace.shared.open(item.url)
                self?.dismissFloatingBanner()
            },
            onReveal: { [weak self] in
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
                self?.dismissFloatingBanner()
            },
            onCopy: { [weak self] in
                FileShelfStore.shared.copyFileToClipboard(item)
                self?.dismissFloatingBanner()
            },
            onOpenShelf: { [weak self] in
                NotificationCenter.default.post(name: .hookExpand, object: IslandView.upload)
                self?.dismissFloatingBanner()
            },
            onDismiss: { [weak self] in
                self?.dismissFloatingBanner()
            },
            onHoverChange: { [weak self] hovering in
                if hovering {
                    self?.dismissWorkItem?.cancel()
                } else {
                    self?.scheduleAutoDismiss(after: 3.5)
                }
            }
        )
        panel.contentView = NSHostingView(rootView: view)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            panel.animator().alphaValue = 1
        }

        toastPanel = panel
        scheduleAutoDismiss(after: 7.0)
    }

    private func scheduleAutoDismiss(after seconds: TimeInterval) {
        dismissWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.dismissFloatingBanner()
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func dismissFloatingBanner() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        guard let panel = toastPanel else { return }
        toastPanel = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in panel.close() }
        })
    }
}

private struct PhoneIncomingFileBannerView: View {
    let item: FileShelfItem
    let device: String
    let onOpen: () -> Void
    let onReveal: () -> Void
    let onCopy: () -> Void
    let onOpenShelf: () -> Void
    let onDismiss: () -> Void
    let onHoverChange: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                HStack(spacing: 9) {
                    thumbnail
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 6))

                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 5) {
                            Image(systemName: "iphone.and.arrow.forward")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Color(hex: "#34D399"))
                            Text("File from \(device)")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color(hex: "#34D399"))
                                .lineLimit(1)
                        }
                        Text(item.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color(hex: "#F5F6F8"))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
                .overlay(FileShelfDragSourceView(url: item.url, isImage: item.isImage))

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(hex: "#8E939C"))
                        .frame(width: 20, height: 20)
                        .background(Color.white.opacity(0.06))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                Text(item.formattedSize)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(Color(hex: "#8E939C"))
                Spacer()
                bannerButton("Open", accent: true, action: onOpen)
                bannerButton("Finder", accent: false, action: onReveal)
                bannerButton("Copy", accent: false, action: onCopy)
                bannerButton("Shelf", accent: false, action: onOpenShelf)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: "#14161A").opacity(0.96))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onHover { onHoverChange($0) }
    }

    private func bannerButton(_ title: String, accent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(accent ? Color(hex: "#0B0C0E") : Color(hex: "#E5E7EB"))
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(accent ? Color(hex: "#34D399") : Color.white.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var thumbnail: some View {
        if item.isImage, let nsImg = NSImage(contentsOf: item.url) {
            Image(nsImage: nsImg)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            let icon = NSWorkspace.shared.icon(forFile: item.path)
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .padding(3)
                .background(Color.white.opacity(0.07))
        }
    }
}
#endif
