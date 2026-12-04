#if !APPSTORE
import SwiftUI
import AppKit

@MainActor
final class CleanStorageModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case explorer
        case sweeps
        case large

        var id: String { rawValue }
        var label: String {
            switch self {
            case .explorer: "Explorer"
            case .sweeps: "Sweeps"
            case .large: "Large"
            }
        }
    }

    @Published var activeTab: Tab = .explorer
    @Published var sortOrder: StorageSortOrder = .largest
    @Published var root = URL(fileURLWithPath: "/System/Volumes/Data")
    @Published var result: StorageScan?
    @Published var selected: StorageEntry?
    @Published var scanning = false
    @Published var scanStartedAt: Date?
    @Published var progress = StorageScanProgress(visited: 0, total: nil)
    @Published var volumeInfo: StorageVolumeInfo? = CleanStorage.volumeInfo(for: URL(fileURLWithPath: "/System/Volumes/Data"))

    // Smart Sweeps state
    @Published var sweepResult: StorageSweepResult?
    @Published var sweepCategory: StorageSweepCategory? = nil
    @Published var sweepScanning = false
    @Published var sweepStartedAt: Date?
    @Published var sweepProgress = StorageSweepProgress(label: "", fraction: 0)
    @Published var sweepMessage = "Sweeps run only when you click Scan Sweeps. Active projects (< 14d) are flagged."
    @Published var selectedSweep: StorageSweepItem?
    @Published var hideActiveProjects = false

    var entries: [StorageEntry] { result?.entries(in: root, sortedBy: sortOrder) ?? [] }
    var largeEntries: [StorageEntry] { result?.largeFiles(minBytes: 50 * 1024 * 1024) ?? [] }
    var currentNode: StorageEntry? { result?.nodes[root.standardizedFileURL.path] }
    var canGoBack: Bool {
        (result.map { root.path != $0.root.path } ?? false) || !historyStack.isEmpty
    }

    var filteredSweepItems: [StorageSweepItem] {
        let base = sweepResult?.items(in: sweepCategory) ?? []
        return hideActiveProjects ? base.filter { !$0.activeProject } : base
    }

    private var historyStack: [(root: URL, result: StorageScan)] = []

    func refreshVolumeInfo() {
        volumeInfo = CleanStorage.volumeInfo(for: root)
    }

    func open(_ url: URL) {
        guard !scanning, let result,
              let entry = result.nodes[url.standardizedFileURL.path],
              entry.directory, !entry.symbolicLink else { return }
        if result.children[entry.id] != nil {
            root = entry.url
            selected = nil
            refreshVolumeInfo()
        } else {
            // Leaf node beyond maxDepth: lazily expand 3 more levels while remembering parent snapshot.
            historyStack.append((root: root, result: result))
            scan(entry.url, clearHistory: false)
        }
    }

    func back() {
        guard !scanning else { return }
        if let result, root.path != result.root.path {
            open(root.deletingLastPathComponent())
        } else if let prev = historyStack.popLast() {
            root = prev.root
            result = prev.result
            selected = nil
            refreshVolumeInfo()
        }
    }

    @Published var message = "Scan runs only when you click Scan. No file contents are read."
    private var worker: Task<StorageScan, Error>?
    private var generation = UUID()
    private var sweepWorker: Task<StorageSweepResult, Error>?
    private var sweepGeneration = UUID()

    func cancel() {
        generation = UUID()
        worker?.cancel()
        worker = nil
        scanning = false
        message = "Scan cancelled. Previous results may be outdated."
    }

    func cancelSweep() {
        sweepGeneration = UUID()
        sweepWorker?.cancel()
        sweepWorker = nil
        sweepScanning = false
        sweepMessage = "Sweep cancelled. Previous results may be outdated."
    }

    func scan(_ url: URL? = nil, clearHistory: Bool = true) {
        worker?.cancel()
        let token = UUID()
        generation = token
        if clearHistory { historyStack.removeAll() }
        if let url { root = url }
        let target = root
        refreshVolumeInfo()
        scanning = true
        scanStartedAt = Date()
        progress = StorageScanProgress(visited: 0, total: nil)
        result = nil
        selected = nil
        message = "Scanning with multi-core getattrlistbulk. Inaccessible folders and other volumes are skipped."
        let report: @Sendable (StorageScanProgress) -> Void = { [weak self] update in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.scanning else { return }
                self.progress = update
                if let label = update.label {
                    self.message = label
                } else {
                    self.message = update.phase == .aggregating
                        ? "Measuring folder sizes…"
                        : "Discovering items…"
                }
            }
        }
        let task = Task.detached(priority: .utility) {
            try await CleanStorage.scanTree(target, maxDepth: 3, progress: report)
        }
        worker = task
        Task {
            do {
                let value = try await task.value
                guard generation == token else { return }
                result = value
                refreshVolumeInfo()
                let totalBytes = value.nodes[value.root.path]?.bytes ?? 0
                let sizeStr = totalBytes == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: Int64(clamping: totalBytes), countStyle: .file)
                message = "\(sizeStr) · \(value.visited) items · \(value.skipped) skipped · scan finished. Allocated estimates only, not reclaimable space."
            } catch {
                guard generation == token else { return }
                message = "Scan failed: \(error.localizedDescription)"
            }
            guard generation == token else { return }
            scanning = false
            worker = nil
        }
    }

    func scanSweeps(customWorkspaces: [URL] = []) {
        sweepWorker?.cancel()
        let token = UUID()
        sweepGeneration = token
        sweepScanning = true
        sweepStartedAt = Date()
        sweepProgress = StorageSweepProgress(label: "Starting sweep…", fraction: 0.02)
        sweepResult = nil
        selectedSweep = nil
        sweepMessage = "Scanning dev artifacts, Xcode/mobile SDKs, package caches & AI caches…"
        let report: @Sendable (StorageSweepProgress) -> Void = { [weak self] update in
            Task { @MainActor [weak self] in
                guard let self, self.sweepGeneration == token, self.sweepScanning else { return }
                self.sweepProgress = update
                self.sweepMessage = update.label
            }
        }
        let task = Task.detached(priority: .utility) {
            try CleanStorage.scanSweeps(customWorkspaces: customWorkspaces, progress: report)
        }
        sweepWorker = task
        Task {
            do {
                let value = try await task.value
                guard sweepGeneration == token else { return }
                sweepResult = value
                refreshVolumeInfo()
                let totalStr = ByteCountFormatter.string(fromByteCount: Int64(clamping: value.totalBytes), countStyle: .file)
                let secs = String(format: "%.1f", value.durationSeconds)
                sweepMessage = "\(value.items.count) targets · ~\(totalStr) allocated · \(secs)s. Allocated estimates only; Trash to remove."
            } catch {
                guard sweepGeneration == token else { return }
                sweepMessage = "Sweep failed: \(error.localizedDescription)"
            }
            guard sweepGeneration == token else { return }
            sweepScanning = false
            sweepWorker = nil
        }
    }

    func dropSweepItem(id: String) {
        if selectedSweep?.id == id { selectedSweep = nil }
        guard let existing = sweepResult else { return }
        sweepResult = StorageSweepResult(
            items: existing.items.filter { $0.id != id },
            scannedWorkspaces: existing.scannedWorkspaces,
            durationSeconds: existing.durationSeconds
        )
    }
}

@MainActor
enum StorageConfirmation {
    static func present(_ alert: NSAlert, on window: NSWindow,
                        completion: @escaping @MainActor (Bool) -> Void) {
        guard window.attachedSheet == nil else { completion(false); return }
        NSApp.activate(ignoringOtherApps: true)
        alert.beginSheetModal(for: window) { response in
            completion(response == .alertSecondButtonReturn)
        }
    }
}

struct CleanStorageIslandView: View {
    @ObservedObject var state: AppState
    @ObservedObject private var model: CleanStorageModel
    private var selected: StorageEntry? {
        get { model.selected }
        nonmutating set { model.selected = newValue }
    }

    init(state: AppState) {
        self.state = state
        self.model = state.cleanStorage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            headerBar
            if let vol = model.volumeInfo {
                volumeBar(vol)
            }
            switch model.activeTab {
            case .explorer:
                explorerContent
            case .sweeps:
                sweepsContent
            case .large:
                largeFilesContent
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onAppear { model.refreshVolumeInfo() }
    }

    // MARK: - Header & Volume Bar

    private var headerBar: some View {
        HStack(spacing: 6) {
            Button {
                state.setFocus(PillCatalog.systemMonitorPillId)
                state.view = .systemMonitor
            } label: {
                Image(systemName: "arrow.up")
            }
            .help("Open System Monitor")
            .accessibilityLabel("Open System Monitor")

            Text("Clean Storage").font(.system(size: 13, weight: .semibold))

            Picker("Mode", selection: $model.activeTab) {
                ForEach(CleanStorageModel.Tab.allCases) { tab in
                    Text(tab.label).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 195)

            Spacer(minLength: 4)

            if model.activeTab == .sweeps {
                if model.sweepScanning {
                    ProgressView(value: model.sweepProgress.fraction).frame(width: 56)
                    Button("Cancel") { model.cancelSweep() }
                } else {
                    Button("Scan Sweeps") { model.scanSweeps() }
                        .help("Scan dev artifacts, Xcode/mobile SDKs, package caches, AI & user caches")
                }
            } else {
                if model.scanning {
                    if let fraction = model.progress.fraction {
                        ProgressView(value: fraction).frame(width: 56)
                        Text("\(Int(fraction * 100))%").monospacedDigit()
                            .accessibilityLabel("Aggregating folder sizes \(Int(fraction * 100)) percent")
                    } else {
                        ProgressView().controlSize(.small)
                        Text("\(model.progress.visited)").monospacedDigit()
                    }
                    Button("Cancel") { model.cancel() }
                } else {
                    Button("Folder…") { chooseFolder() }
                        .help("Choose a folder to scan")
                    Button("Scan Mac") { selected = nil; model.scan(URL(fileURLWithPath: "/System/Volumes/Data")) }
                        .help("Scan accessible items on the Mac data volume")
                    Button("Scan") { selected = nil; model.scan() }
                        .help("Scan the currently displayed folder and its descendants")
                }
            }
        }
    }

    private func volumeBar(_ vol: StorageVolumeInfo) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let usedW = w * vol.usedFraction
                let purgeW = w * vol.purgeableFraction
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.white.opacity(0.10))
                    HStack(spacing: 0) {
                        Rectangle()
                            .fill(vol.usedFraction > 0.88 ? Color(hex: "#F87171") : Color(hex: "#60A5FA"))
                            .frame(width: usedW)
                        if purgeW > 1 {
                            Rectangle()
                                .fill(Color(hex: "#FBBF24"))
                                .frame(width: purgeW)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                }
            }
            .frame(height: 5)

            HStack(spacing: 8) {
                Text(vol.volumeName).fontWeight(.medium)
                Text("Used \(Self.formatBytes(UInt64(max(0, vol.usedBytes))))")
                    .foregroundStyle(Color(hex: "#AEB4BE"))
                if vol.purgeableBytes >= 100 * 1024 * 1024 {
                    Text("Purgeable \(Self.formatBytes(UInt64(vol.purgeableBytes)))")
                        .foregroundStyle(Color(hex: "#FBBF24"))
                }
                Spacer()
                Text("Free \(Self.formatBytes(UInt64(max(0, vol.importantAvailableBytes)))) / \(Self.formatBytes(UInt64(max(0, vol.totalBytes))))")
                    .foregroundStyle(Color(hex: "#AEB4BE"))
            }
            .font(.system(size: 10))
            .monospacedDigit()
        }
    }

    // MARK: - Explorer Tab

    private var explorerContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if model.canGoBack {
                    Button { model.back() } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(model.scanning)
                    .help("Back to parent folder in scan results")
                    .accessibilityLabel("Back to parent folder")
                }
                Text(model.root.path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(model.root.path)
                Spacer(minLength: 4)
                if let node = model.currentNode {
                    Text(Self.formatBytes(node.bytes))
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color(hex: "#E2E8F0"))
                }
                Picker("Sort", selection: $model.sortOrder) {
                    ForEach(StorageSortOrder.allCases) { order in
                        Text(order.label).tag(order)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 82)
            }

            HStack(spacing: 6) {
                Text(model.message)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: "#AEB4BE"))
                    .lineLimit(2)
                if let snapshot = model.result, snapshot.skipped > 0, !CleanStorage.hasFullDiskAccess() {
                    Spacer(minLength: 4)
                    Button("Grant FDA…") { openFullDiskAccessSettings() }
                        .font(.system(size: 10))
                        .help("Open System Settings → Privacy & Security → Full Disk Access to scan protected folders")
                }
            }

            if let snapshot = model.result {
                Text("Snapshot — Scan to refresh. Hard links counted once; dataless cloud files count as 0. APFS clones and purgeable space prevent predicting freed bytes."
                     + (snapshot.nodes[model.root.path]?.incomplete == true ? " This folder is partially scanned." : ""))
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: "#AEB4BE"))
            }

            if model.scanning {
                scanningStatusView(
                    title: "Scanning \(model.root.lastPathComponent.isEmpty ? model.root.path : model.root.lastPathComponent)…",
                    detail: model.message,
                    icon: "externaldrive",
                    fraction: model.progress.fraction,
                    visited: model.progress.visited,
                    scannedBytes: model.progress.scannedBytes,
                    startedAt: model.scanStartedAt
                )
            } else {
                let rows = model.entries
                let maxBytes = max(1, rows.map(\.bytes).max() ?? 1)
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { item in
                            entryRow(item, maxBytes: maxBytes, showRelativePath: false, showDrillDown: true)
                        }
                    }
                }
            }

            selectionFooter(for: selected, hint: nil, onTrashed: { _ in
                selected = nil
                model.result = nil
                model.refreshVolumeInfo()
                model.message = "Moved to Trash. Click Scan to refresh. Freed space is not guaranteed, even after emptying Trash."
            })
        }
    }

    // MARK: - Sweeps Tab

    private var sweepsContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        sweepFilterPill(title: "All", category: nil)
                        ForEach(StorageSweepCategory.allCases) { cat in
                            sweepFilterPill(title: cat.title, category: cat)
                        }
                    }
                }
                Toggle("Hide Active", isOn: $model.hideActiveProjects)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10))
                    .help("Hide developer build artifacts for projects modified in the last 14 days")
            }

            Text(model.sweepMessage)
                .font(.system(size: 10))
                .foregroundStyle(Color(hex: "#AEB4BE"))
                .lineLimit(2)

            let items = model.filteredSweepItems
            let maxBytes = max(1, items.map(\.bytes).max() ?? 1)
            if model.sweepScanning {
                scanningStatusView(
                    title: "Scanning Smart Sweeps…",
                    detail: model.sweepMessage,
                    icon: "sparkles",
                    fraction: model.sweepProgress.fraction,
                    visited: 0,
                    scannedBytes: 0,
                    startedAt: model.sweepStartedAt
                )
            } else if items.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.sweepResult == nil
                         ? "Click Scan Sweeps to find stale node_modules, .build, target, Xcode DerivedData, package caches, and AI caches."
                         : "No sweep targets match this filter.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: "#AEB4BE"))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(items) { item in
                            sweepRow(item, maxBytes: maxBytes)
                        }
                    }
                }
            }

            selectionFooter(
                for: model.selectedSweep?.entry,
                hint: model.selectedSweep.map { "\($0.rebuildHint) · \($0.itemCount) items" },
                onTrashed: { trashed in
                    model.dropSweepItem(id: trashed.id)
                    model.refreshVolumeInfo()
                    model.sweepMessage = "Moved ‘\(trashed.url.lastPathComponent)’ to Trash. Re-scan to refresh totals."
                }
            )
        }
    }

    private func sweepFilterPill(title: String, category: StorageSweepCategory?) -> some View {
        let active = model.sweepCategory == category
        return Button {
            model.sweepCategory = category
        } label: {
            Text(title)
                .font(.system(size: 10, weight: active ? .semibold : .regular))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(active ? Color.white.opacity(0.20) : Color.white.opacity(0.06))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func sweepRow(_ item: StorageSweepItem, maxBytes: UInt64) -> some View {
        let isSelected = model.selectedSweep?.id == item.id
        let fraction = min(1, Double(item.bytes) / Double(maxBytes))
        let badgeColor: Color = item.activeProject
            ? Color(hex: "#34D399")
            : item.caution
                ? Color(hex: "#FB923C")
                : item.category == .devArtifacts
                    ? Color(hex: "#FBBF24")
                    : Color(hex: "#94A3B8")

        return Button {
            model.selectedSweep = item
        } label: {
            ZStack(alignment: .leading) {
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(hex: "#60A5FA").opacity(isSelected ? 0.16 : 0.08))
                        .frame(width: max(2, geo.size.width * fraction))
                }
                HStack(spacing: 6) {
                    Image(systemName: item.category.symbolName)
                        .foregroundStyle(Color(hex: "#AEB4BE"))
                        .frame(width: 14)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(item.subtitle)
                            .font(.system(size: 9))
                            .foregroundStyle(Color(hex: "#8E939C"))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Text(item.badge)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(badgeColor.opacity(0.14))
                        .clipShape(Capsule())
                    Text((item.entry.incomplete ? "≥ " : "") + Self.formatBytes(item.bytes))
                        .monospacedDigit()
                        .frame(minWidth: 56, alignment: .trailing)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
            }
            .background(isSelected ? Color.white.opacity(0.14) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Large Files Tab

    private var largeFilesContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            let items = model.largeEntries
            if model.scanning {
                scanningStatusView(
                    title: "Scanning for large files…",
                    detail: model.message,
                    icon: "doc.badge.gearshape",
                    fraction: model.progress.fraction,
                    visited: model.progress.visited,
                    scannedBytes: model.progress.scannedBytes,
                    startedAt: model.scanStartedAt
                )
            } else if model.result == nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Run Scan or Scan Mac to inspect files ≥ 50 MB across the scanned snapshot with zero extra disk I/O.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: "#AEB4BE"))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else if items.isEmpty {
                Text("No local files ≥ 50 MB found in the current snapshot.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: "#AEB4BE"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                Text("Top \(items.count) local files ≥ 50 MB in snapshot (sorted largest first).")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: "#AEB4BE"))
                let maxBytes = max(1, items.map(\.bytes).max() ?? 1)
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(items) { item in
                            entryRow(item, maxBytes: maxBytes, showRelativePath: true, showDrillDown: false)
                        }
                    }
                }
            }

            selectionFooter(for: selected, hint: nil, onTrashed: { _ in
                selected = nil
                model.result = nil
                model.refreshVolumeInfo()
                model.message = "Moved to Trash. Click Scan to refresh. Freed space is not guaranteed, even after emptying Trash."
            })
        }
    }

    // MARK: - Shared Rows & Footer

    private func entryRow(_ item: StorageEntry, maxBytes: UInt64, showRelativePath: Bool, showDrillDown: Bool) -> some View {
        let isSelected = selected?.id == item.id
        let fraction = item.dataless ? 0.0 : min(1, Double(item.bytes) / Double(maxBytes))
        let age = item.ageDays()

        return HStack(spacing: 6) {
            Button {
                selected = item
            } label: {
                ZStack(alignment: .leading) {
                    if fraction > 0.01 {
                        GeometryReader { geo in
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color(hex: "#60A5FA").opacity(isSelected ? 0.16 : 0.08))
                                .frame(width: max(2, geo.size.width * fraction))
                        }
                    }
                    HStack(spacing: 6) {
                        Image(systemName: item.dataless ? "icloud" : item.symbolicLink ? "link" : item.directory ? "folder" : "doc")
                            .foregroundStyle(item.dataless ? Color(hex: "#38BDF8") : Color(hex: "#AEB4BE"))
                            .frame(width: 14)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.url.lastPathComponent)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if showRelativePath {
                                Text(item.url.deletingLastPathComponent().path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))
                                    .font(.system(size: 9))
                                    .foregroundStyle(Color(hex: "#8E939C"))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer(minLength: 4)
                        if model.sortOrder == .oldest || showRelativePath || age >= 90 {
                            Text("\(age)d")
                                .font(.system(size: 9))
                                .monospacedDigit()
                                .foregroundStyle(age >= 90 ? Color(hex: "#FBBF24") : Color(hex: "#8E939C"))
                        }
                        if item.dataless {
                            Text("Cloud")
                                .font(.system(size: 10))
                                .foregroundStyle(Color(hex: "#38BDF8"))
                        } else {
                            Text((item.incomplete ? "≥ " : "") + Self.formatBytes(item.bytes))
                                .monospacedDigit()
                        }
                    }
                    .padding(6)
                }
                .background(isSelected ? Color.white.opacity(0.14) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showDrillDown && item.directory && !item.symbolicLink {
                Button { model.open(item.url) } label: { Image(systemName: "chevron.right") }
                    .help("Open \(item.url.lastPathComponent) in scan results")
            }
        }
    }

    @ViewBuilder
    private func selectionFooter(for item: StorageEntry?, hint: String?, onTrashed: @escaping @MainActor (StorageEntry) -> Void) -> some View {
        if let item {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Button("Find in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                    Button("Ask AI") { ask(item) }.disabled(state.stateOverride == .thinking)
                    Spacer()
                    Button("Delete…", role: .destructive) { trash(item, onTrashed: onTrashed) }
                        .disabled(CleanStorage.trashBlockReason(item) != nil)
                        .help(CleanStorage.trashBlockReason(item) ?? "Move to Trash after confirmation")
                }
                Text(item.url.path)
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.url.path)
                if let hint {
                    Text(hint)
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#AEB4BE"))
                        .lineLimit(1)
                }
                if let reason = CleanStorage.trashBlockReason(item) {
                    Text(reason).font(.system(size: 10)).foregroundStyle(Color(hex: "#FB923C"))
                }
            }
        } else if !model.scanning && !model.sweepScanning {
            Text("Select an item for Finder, Ask AI or Delete. Delete moves to Trash; no permanent deletion.")
                .font(.system(size: 10))
                .foregroundStyle(Color(hex: "#AEB4BE"))
        }
    }

    // MARK: - Animated Scanning Status View

    private func scanningStatusView(
        title: String,
        detail: String,
        icon: String,
        fraction: Double?,
        visited: Int,
        scannedBytes: UInt64,
        startedAt: Date?
    ) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let now = context.date
            let elapsed = max(0, startedAt.map { now.timeIntervalSince($0) } ?? 0)
            let spinAngle = elapsed.truncatingRemainder(dividingBy: 1.4) / 1.4 * 360.0
            let pulse = (sin(elapsed * 3.6) + 1.0) / 2.0
            let shimmerPhase = elapsed.truncatingRemainder(dividingBy: 1.6) / 1.6
            let pct = max(0.03, min(0.99, fraction ?? 0.25))

            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .stroke(Color(hex: "#60A5FA").opacity(0.14 + pulse * 0.20), lineWidth: 2)
                        .frame(width: 44 + pulse * 10, height: 44 + pulse * 10)
                    Circle()
                        .stroke(Color.white.opacity(0.10), lineWidth: 2.5)
                        .frame(width: 38, height: 38)
                    Circle()
                        .trim(from: 0.0, to: 0.32)
                        .stroke(
                            AngularGradient(
                                colors: [Color(hex: "#60A5FA").opacity(0.1), Color(hex: "#38BDF8"), Color(hex: "#60A5FA")],
                                center: .center
                            ),
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                        )
                        .frame(width: 38, height: 38)
                        .rotationEffect(.degrees(spinAngle))
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(hex: "#60A5FA"))
                }
                .frame(height: 54)

                VStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#AEB4BE"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                // Animated progress bar with moving highlight shimmer
                GeometryReader { geo in
                    let w = max(1, geo.size.width)
                    let fillW = max(12, w * pct)
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.10))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [Color(hex: "#3B82F6"), Color(hex: "#38BDF8")],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: fillW)
                            .overlay(
                                LinearGradient(
                                    colors: [.clear, Color.white.opacity(0.45), .clear],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: 48)
                                .offset(x: (shimmerPhase * (fillW + 64)) - 32)
                                .mask(Capsule())
                            )
                            .animation(.easeOut(duration: 0.2), value: pct)
                    }
                }
                .frame(maxWidth: 320, maxHeight: 6)

                HStack(spacing: 12) {
                    Label(String(format: "%.1fs", elapsed), systemImage: "clock")
                    if visited > 0 {
                        Label("\(visited.formatted()) items", systemImage: "doc.on.doc")
                    }
                    if scannedBytes > 0 {
                        Label(Self.formatBytes(scannedBytes), systemImage: "internaldrive")
                    }
                    if let fraction {
                        Text("\(Int(fraction * 100))%")
                            .fontWeight(.semibold)
                            .foregroundStyle(Color(hex: "#60A5FA"))
                    }
                }
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(Color(hex: "#AEB4BE"))
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(0.03))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    // MARK: - Actions

    private static func formatBytes(_ bytes: UInt64) -> String {
        guard bytes > 0 else { return "0 B" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    private func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan"
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            selected = nil
            model.scan(url)
        }
    }

    private func ask(_ item: StorageEntry) {
        guard !ClaudeService.shared.chatInFlight else { return }
        let metadata = CleanStorage.metadata(item)
        let alert = NSAlert()
        alert.messageText = "Ask \(state.chatProvider.displayName) about this item?"
        alert.informativeText = "Only the metadata below will be sent, not file contents or chat history. Names and paths may be sensitive. AI advice cannot guarantee deletion safety. This opens a new chat."
        let preview = NSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 180))
        preview.string = metadata
        preview.isEditable = false
        preview.isVerticallyResizable = true
        preview.autoresizingMask = [.width]
        preview.textContainer?.widthTracksTextView = true
        preview.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 180))
        scroll.hasVerticalScroller = true
        scroll.documentView = preview
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Send Metadata")
        guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeKey }) else {
            model.message = "Could not open confirmation. Reopen Clean Storage and try again."
            return
        }
        StorageConfirmation.present(alert, on: window) { confirmed in
            guard confirmed else { return }
            Task { @MainActor in
                await ClaudeService.shared.assessStorage(metadata: metadata, state: state)
            }
        }
    }

    private func trash(_ item: StorageEntry, onTrashed: @escaping @MainActor (StorageEntry) -> Void) {
        guard CleanStorage.trashBlockReason(item) == nil else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move ‘\(item.url.lastPathComponent)’ to Trash?"
        alert.informativeText = "\(item.url.path)\nEstimated allocated size: \(Self.formatBytes(item.bytes))\n\nThis may affect personal files or apps. AI advice is not a guarantee. Contents may have changed since scanning. Moving to Trash does not free space. Even after emptying Trash, APFS snapshots and shared blocks may retain data."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
        guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeKey }) else {
            model.message = "Could not open confirmation. Reopen Clean Storage and try again."
            return
        }
        StorageConfirmation.present(alert, on: window) { confirmed in
            guard confirmed else { return }
            do {
                _ = try CleanStorage.moveToTrash(item)
                onTrashed(item)
            } catch {
                model.message = "Item was not moved to Trash: \(error.localizedDescription)"
            }
        }
    }
}
#endif
