import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FileShelfItem: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String
    var path: String
    var byteSize: Int64
    var isImage: Bool
    var addedAt: Date = Date()

    var url: URL { URL(fileURLWithPath: path) }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: max(0, byteSize), countStyle: .file)
    }
}

@MainActor
final class FileShelfStore: ObservableObject {
    static let shared = FileShelfStore()
    static let maxItems = 40
    static let retentionDays: TimeInterval = 7 * 24 * 60 * 60

    @Published private(set) var items: [FileShelfItem] = []

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "tif", "bmp", "svg", "ico"
    ]

    static var shelfDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Coucou/shelf", isDirectory: true)
    }

    private static var manifestURL: URL {
        shelfDir.appendingPathComponent("shelf.json")
    }

    private init() {
        load()
    }

    @discardableResult
    func addFiles(_ urls: [URL]) -> [FileShelfItem] {
        guard !urls.isEmpty else { return [] }
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.shelfDir, withIntermediateDirectories: true)

        var added: [FileShelfItem] = []
        for source in urls {
            guard fm.fileExists(atPath: source.path) else { continue }
            let name = source.lastPathComponent
            let dest = uniqueDestination(for: source, in: Self.shelfDir)
            let finalURL: URL
            if dest.standardizedFileURL.path == source.standardizedFileURL.path {
                finalURL = source
            } else if (try? fm.copyItem(at: source, to: dest)) != nil {
                try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
                finalURL = dest
            } else {
                // Fallback to original URL if copy fails (e.g. very large/permissioned file)
                finalURL = source
            }

            let attrs = try? fm.attributesOfItem(atPath: finalURL.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let ext = finalURL.pathExtension.lowercased()
            let item = FileShelfItem(
                name: name,
                path: finalURL.path,
                byteSize: size,
                isImage: Self.imageExtensions.contains(ext),
                addedAt: Date()
            )
            items.removeAll { $0.path == item.path }
            items.insert(item, at: 0)
            added.append(item)
        }

        if items.count > Self.maxItems {
            let dropped = items.suffix(from: Self.maxItems)
            for old in dropped { removeManagedFileIfOwned(old.url) }
            items = Array(items.prefix(Self.maxItems))
        }
        sweepExpired()
        save()
        return added
    }

    /// Pastes copied files from Finder or copied images/screenshots directly into the File Shelf.
    @discardableResult
    func pasteFromClipboard() -> Bool {
        let board = NSPasteboard.general

        // 1. Copied file URLs (e.g. ⌘C on files in Finder)
        if let urls = board.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            return !addFiles(urls).isEmpty
        }

        // 2. Copied image / screenshot (e.g. ⌃⌘⇧4 or Copy Image in browser)
        if let image = NSImage(pasteboard: board),
           let pngData = Self.pngData(from: image) {
            let fm = FileManager.default
            try? fm.createDirectory(at: Self.shelfDir, withIntermediateDirectories: true)
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyyMMdd-HHmmss"
            let fileName = "Image-\(df.string(from: Date())).png"
            let target = uniqueFilename(fileName, in: Self.shelfDir)
            do {
                try pngData.write(to: target, options: .atomic)
                let item = FileShelfItem(
                    name: target.lastPathComponent,
                    path: target.path,
                    byteSize: Int64(pngData.count),
                    isImage: true,
                    addedAt: Date()
                )
                items.insert(item, at: 0)
                if items.count > Self.maxItems {
                    let dropped = items.suffix(from: Self.maxItems)
                    for old in dropped { removeManagedFileIfOwned(old.url) }
                    items = Array(items.prefix(Self.maxItems))
                }
                save()
                return true
            } catch {
                return false
            }
        }

        return false
    }

    func pickFilesFromDisk() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add to Shelf"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            _ = addFiles(panel.urls)
        }
    }

    func remove(_ item: FileShelfItem) {
        items.removeAll { $0.id == item.id }
        removeManagedFileIfOwned(item.url)
        save()
    }

    func clearAll() {
        for item in items { removeManagedFileIfOwned(item.url) }
        items.removeAll()
        save()
    }

    func copyFileToClipboard(_ item: FileShelfItem) {
        let board = NSPasteboard.general
        board.clearContents()
        var objects: [NSPasteboardWriting] = [item.url as NSURL]
        if item.isImage, let img = NSImage(contentsOf: item.url) {
            objects.append(img)
        }
        board.writeObjects(objects)
    }

    func copyPath(_ item: FileShelfItem) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(item.path, forType: .string)
    }

    func revealInFinder(_ item: FileShelfItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    /// Sends a shelved file to Coucou Chat ("Ask a question about it").
    func uploadToChat(_ item: FileShelfItem, state: AppState) {
        state.droppedFile = DroppedFile(url: item.url, name: item.name)
        state.promptContext = .file(name: item.name, fileURL: item.url)
        withAnimation(.easeInOut(duration: 0.22)) {
            state.view = .prompt
        }
    }

    /// Sends a shelved file to Coucou Mail ("Send by email").
    func uploadToEmail(_ item: FileShelfItem, state: AppState) {
        state.droppedFile = DroppedFile(url: item.url, name: item.name)
        withAnimation(.easeInOut(duration: 0.22)) {
            state.view = .mail
        }
    }

    func dragItemProvider(for item: FileShelfItem) -> NSItemProvider {
        NSItemProvider(contentsOf: item.url) ?? NSItemProvider(object: item.url as NSURL)
    }

    // MARK: - Persistence & Cleanup

    private func load() {
        let fm = FileManager.default
        if let data = try? Data(contentsOf: Self.manifestURL) {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            if let decoded = try? dec.decode([FileShelfItem].self, from: data) {
                items = decoded.filter { fm.fileExists(atPath: $0.path) }
            }
        }
        sweepExpired()
    }

    private func save() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        guard let data = try? enc.encode(items) else { return }
        try? FileManager.default.createDirectory(at: Self.shelfDir, withIntermediateDirectories: true)
        try? data.write(to: Self.manifestURL, options: .atomic)
    }

    private func sweepExpired(now: Date = Date()) {
        let fm = FileManager.default
        let expired = items.filter { now.timeIntervalSince($0.addedAt) > Self.retentionDays || !fm.fileExists(atPath: $0.path) }
        guard !expired.isEmpty else { return }
        for item in expired { removeManagedFileIfOwned(item.url) }
        let expiredIds = Set(expired.map(\.id))
        items.removeAll { expiredIds.contains($0.id) }
        save()
    }

    private func removeManagedFileIfOwned(_ url: URL) {
        let shelfRoot = Self.shelfDir.standardizedFileURL.path
        let target = url.standardizedFileURL.path
        guard target.hasPrefix(shelfRoot + "/"), target != Self.manifestURL.standardizedFileURL.path else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func uniqueDestination(for source: URL, in dir: URL) -> URL {
        let first = dir.appendingPathComponent(source.lastPathComponent)
        if first.standardizedFileURL.path == source.standardizedFileURL.path { return source }
        return uniqueFilename(source.lastPathComponent, in: dir)
    }

    private func uniqueFilename(_ name: String, in dir: URL) -> URL {
        let fm = FileManager.default
        let first = dir.appendingPathComponent(name)
        if !fm.fileExists(atPath: first.path) { return first }
        let url = URL(fileURLWithPath: name)
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "" : ".\(url.pathExtension)"
        for i in 2..<1000 {
            let candidate = dir.appendingPathComponent("\(stem) (\(i))\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return dir.appendingPathComponent("\(UUID().uuidString)\(ext)")
    }

    private static func pngData(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

// MARK: - Unified File Shelf & Upload View

struct FileShelfUploadView: View {
    @ObservedObject var state: AppState
    @ObservedObject private var shelf = FileShelfStore.shared
    #if !APPSTORE
    @ObservedObject private var phone = PhoneBridgeStore.shared
    #endif
    @State private var feedbackTag: String? = nil
    @State private var pasteEmptyNotice = false

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 8) {
                headerRow

                if shelf.items.isEmpty {
                    emptyDropZone
                } else {
                    shelfList
                }
            }
            .font(.system(size: 11))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            // Drag-over highlight overlay (also keeps Claude SessionDrop targets active!)
            if state.fileDragOver {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(hex: "#0E0F11").opacity(0.84))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color(hex: "#34D399").opacity(0.75), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    )
                    .overlay {
                        HStack(spacing: 14) {
                            VStack(spacing: 6) {
                                Image(systemName: "tray.and.arrow.down.fill")
                                    .font(.system(size: 24))
                                    .foregroundStyle(Color(hex: "#34D399"))
                                Text("Drop files into File Shelf")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Color(hex: "#F5F6F8"))
                                Text("Hold temporarily, drag to any app, or upload to AI / Email")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Color(hex: "#9AA0AA"))
                            }
                            .frame(maxWidth: .infinity)

                            #if !APPSTORE
                            SessionDropTargets(state: state)
                            #endif
                        }
                        .padding(16)
                    }
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Text("Files & Shelf")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(hex: "#F5F6F8"))

            Text("\(shelf.items.count)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(hex: "#9AA0AA"))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.white.opacity(0.07))
                .clipShape(Capsule())

            if pasteEmptyNotice {
                Text("Clipboard has no image or file")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: "#FBBF24"))
            }
            #if !APPSTORE
            if let tx = phone.activeTransferText {
                HStack(spacing: 4) {
                    if let pct = phone.activeTransferProgress {
                        Text("\(tx) \(Int(pct * 100))%")
                    } else {
                        Text(tx)
                    }
                }
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(Color(hex: "#34D399"))
                .lineLimit(1)
            }
            #endif

            Spacer(minLength: 4)

            Button {
                let ok = shelf.pasteFromClipboard()
                if !ok {
                    pasteEmptyNotice = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { pasteEmptyNotice = false }
                }
            } label: {
                Label("Paste (⌘V)", systemImage: "doc.on.clipboard")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(hex: "#F5F6F8"))
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4.5)
                    .background(Color.white.opacity(0.09))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("Paste copied image, screenshot, or Finder file into Shelf")

            Button {
                shelf.pickFilesFromDisk()
            } label: {
                Label("Add Files", systemImage: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(hex: "#0B0C0E"))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Color(hex: "#60A5FA"))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("Choose files to add to Shelf")

            if !shelf.items.isEmpty {
                Button {
                    shelf.clearAll()
                } label: {
                    Text("Clear")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color(hex: "#9AA0AA"))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4.5)
                        .background(Color.white.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("Clear all shelved files")
            }
        }
    }

    private var emptyDropZone: some View {
        VStack(spacing: 8) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 24))
                .foregroundStyle(Color(hex: "#60A5FA").opacity(0.85))
            Text("Drop files here, paste images (⌘V), or click Add Files")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(hex: "#D5D7DB"))
            HStack(spacing: 6) {
                ForEach(["Images", "Screenshots", "PDF", "Code", "Docs"], id: \.self) { label in
                    Text(label)
                        .font(.system(size: 10))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.07))
                        .foregroundStyle(Color(hex: "#AEB4BE"))
                        .clipShape(Capsule())
                }
            }
            Text("Files stay in your shelf so you can drag them to any app — or upload to Ask AI / Email anytime.")
                .font(.system(size: 10))
                .foregroundStyle(Color(hex: "#8E939C"))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(0.03))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5]))
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var shelfList: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 5) {
                ForEach(shelf.items) { item in
                    shelfRow(item)
                }
            }
        }
    }

    private func shelfRow(_ item: FileShelfItem) -> some View {
        let copyTag = "copy-\(item.id.uuidString)"
        let pathTag = "path-\(item.id.uuidString)"
        let isCopied = feedbackTag == copyTag || feedbackTag == pathTag

        return HStack(spacing: 9) {
            // Left draggable area uses native AppKit NSDraggingSession with NSURL (public.file-url)
            // so Finder folders, Desktop, and all macOS apps accept drag-out directly.
            HStack(spacing: 9) {
                fileThumbnail(for: item)
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(item.formattedSize)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(Color(hex: "#8E939C"))
                        Text("·")
                            .foregroundStyle(Color(hex: "#6B7280"))
                        Text(item.addedAt, style: .relative)
                            .font(.system(size: 9.5))
                            .foregroundStyle(Color(hex: "#8E939C"))
                        Text("· Drag out")
                            .font(.system(size: 9))
                            .foregroundStyle(Color(hex: "#6B7280"))
                    }
                }

                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .overlay(FileShelfDragSourceView(url: item.url, isImage: item.isImage))

            // Upload actions (preserves & enhances Coucou's original Upload Files flow!)
            #if !APPSTORE
            if phone.canShareFiles {
                Button {
                    phone.sendFileToPhone(item.url)
                } label: {
                    Label("Phone", systemImage: "iphone.and.arrow.right.inward")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(hex: "#0B0C0E"))
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 4.5)
                        .background(Color(hex: "#34D399"))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help("Send to \(phone.primaryDeviceName) over encrypted LAN")
            }
            #endif

            Button {
                shelf.uploadToChat(item, state: state)
            } label: {
                Label("Ask AI", systemImage: "sparkles")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color(hex: "#0B0C0E"))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(Color(hex: "#F5F6F8"))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("Upload to Coucou Chat & ask a question about this file")

            Button {
                shelf.uploadToEmail(item, state: state)
            } label: {
                Image(systemName: "envelope")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: "#C5CAD3"))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("Send by email")

            Button {
                shelf.copyFileToClipboard(item)
                flash(copyTag)
            } label: {
                Image(systemName: feedbackTag == copyTag ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10.5))
                    .foregroundStyle(feedbackTag == copyTag ? Color(hex: "#34D399") : Color(hex: "#C5CAD3"))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("Copy file / image to clipboard")

            Button {
                shelf.copyPath(item)
                flash(pathTag)
            } label: {
                Image(systemName: feedbackTag == pathTag ? "checkmark" : "link")
                    .font(.system(size: 10.5))
                    .foregroundStyle(feedbackTag == pathTag ? Color(hex: "#34D399") : Color(hex: "#AEB4BE"))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("Copy file path")

            Button {
                shelf.revealInFinder(item)
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: "#AEB4BE"))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("Reveal in Finder")

            Button {
                shelf.remove(item)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: "#8E939C"))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("Remove from Shelf")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.white.opacity(isCopied ? 0.10 : 0.045))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isCopied ? Color(hex: "#34D399").opacity(0.45) : Color.white.opacity(0.08), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private func fileThumbnail(for item: FileShelfItem) -> some View {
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
                .background(Color.white.opacity(0.06))
        }
    }

    private func flash(_ tag: String) {
        feedbackTag = tag
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if feedbackTag == tag { feedbackTag = nil }
        }
    }
}

// MARK: - Native AppKit File Drag Source (Finder + all macOS apps)

struct FileShelfDragSourceView: NSViewRepresentable {
    let url: URL
    let isImage: Bool

    func makeNSView(context: Context) -> FileShelfDragNSView {
        let view = FileShelfDragNSView(frame: .zero)
        view.fileURL = url
        view.isImage = isImage
        return view
    }

    func updateNSView(_ nsView: FileShelfDragNSView, context: Context) {
        nsView.fileURL = url
        nsView.isImage = isImage
    }
}

final class FileShelfDragNSView: NSView, NSDraggingSource {
    @MainActor static var isDraggingOut: Bool = false

    var fileURL: URL?
    var isImage: Bool = false

    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false

    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let url = fileURL, FileManager.default.fileExists(atPath: url.path) else { return }
        let current = convert(event.locationInWindow, from: nil)
        if let start = mouseDownPoint {
            let dx = current.x - start.x
            let dy = current.y - start.y
            if hypot(dx, dy) < 3 { return }
        }
        didStartDrag = true

        // NSURL conforms to NSPasteboardWriting and writes public.file-url (required by Finder)
        // along with legacy file types accepted by all macOS apps.
        let draggingItem = NSDraggingItem(pasteboardWriter: url as NSURL)
        let preview = dragPreviewImage(for: url)
        let size = preview.size
        let origin = NSPoint(x: current.x - size.width / 2, y: current.y - size.height / 2)
        draggingItem.setDraggingFrame(NSRect(origin: origin, size: size), contents: preview)

        Self.isDraggingOut = true
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
        didStartDrag = false
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link] : []
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        Self.isDraggingOut = false
        mouseDownPoint = nil
        didStartDrag = false
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { false }

    private func dragPreviewImage(for url: URL) -> NSImage {
        let target = NSSize(width: 44, height: 44)
        if isImage, let img = NSImage(contentsOf: url) {
            let scaled = NSImage(size: target)
            scaled.lockFocus()
            NSGraphicsContext.current?.imageInterpolation = .high
            let aspect = img.size.width / max(img.size.height, 1)
            let drawRect: NSRect
            if aspect >= 1 {
                let h = target.width / aspect
                drawRect = NSRect(x: 0, y: (target.height - h) / 2, width: target.width, height: h)
            } else {
                let w = target.height * aspect
                drawRect = NSRect(x: (target.width - w) / 2, y: 0, width: w, height: target.height)
            }
            img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 0.95)
            scaled.unlockFocus()
            return scaled
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 40, height: 40)
        return icon
    }
}
