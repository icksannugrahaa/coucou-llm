import Foundation
import Darwin

@main struct CleanStorageTests {
    static func main() async throws {
        let manager = FileManager.default
        let root = manager.homeDirectoryForCurrentUser.resolvingSymlinksInPath().appendingPathComponent("coucou-storage-test-\(UUID())")
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let folder = root.appendingPathComponent("Downloads")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("sample.txt")
        try Data(repeating: 65, count: 8192).write(to: file)
        try manager.createSymbolicLink(atPath: folder.appendingPathComponent("loop").path, withDestinationPath: root.path)
        let scan = try CleanStorage.scan(root)
        precondition(scan.entries.count == 1)
        precondition(scan.visited == 3, "Symlink must not be traversed")
        let counted = try CleanStorage.countItems(root, progress: { _ in })
        precondition(counted == scan.visited, "Counting must not follow symlinks")
        precondition(StorageScanProgress(visited: 1, total: 4, phase: .aggregating).fraction == 0.25)
        precondition(StorageScanProgress(visited: 5, total: 4, phase: .aggregating).fraction == 1)
        precondition(StorageScanProgress(visited: 0, total: nil).fraction == nil)
        let budgeted = try CleanStorage.scan(root, memoryBudget: 1)
        precondition(budgeted.truncated && budgeted.nodes[root.path]?.incomplete == true)
        let pressured = try CleanStorage.scan(root, residentLimit: 1)
        precondition(pressured.truncated && pressured.visited == 0)
        precondition(scan.entries[0].bytes >= 8192)
        let nested = scan.entries(in: folder)
        precondition(nested.count == 2)
        precondition(nested.allSatisfy { $0.bytes <= scan.entries[0].bytes })
        precondition(scan.nodes[folder.path]?.bytes == scan.entries[0].bytes)
        let hardLink = folder.appendingPathComponent("hard-link.txt")
        try manager.linkItem(at: file, to: hardLink)
        let linked = try CleanStorage.scan(root)
        let linkedChildren = linked.entries(in: folder)
        precondition(linkedChildren.filter { !$0.symbolicLink }.filter { $0.bytes > 0 }.count == 1)
        precondition(linkedChildren.reduce(UInt64(0)) { $0 + $1.bytes } <= linked.entries[0].bytes)
        let limited = try CleanStorage.scan(root, limit: 1)
        precondition(limited.truncated)
        precondition(limited.entries.allSatisfy { $0.incomplete })
        let item = try StorageEntry.read(file)
        try CleanStorage.validate(item)
        let metadata = CleanStorage.metadata(item)
        precondition(!metadata.contains(String(repeating: "A", count: 32)), "Never include contents")
        precondition(metadata.contains("contentsRead"))
        var large = item
        large.bytes = 5_507_350_528
        let largeMetadata = CleanStorage.metadata(large)
        precondition(largeMetadata.utf8.count < 4096, "Folder size must not expand AI payload")
        precondition(!scan.truncated, "Default scan must traverse accessible fixture without cutoff")
        precondition(CleanStorage.assessmentPrompt(metadata).contains("cannot determine"))
        precondition(CleanStorage.trashBlockReason(item, home: root) == nil)
        let folderEntry = try StorageEntry.read(folder)
        let rootEntry = try StorageEntry.read(root)
        precondition(CleanStorage.trashBlockReason(folderEntry, home: root) == nil)
        precondition(CleanStorage.trashBlockReason(rootEntry, home: root) != nil)
        let sensitive = root.appendingPathComponent("Library")
        try manager.createDirectory(at: sensitive, withIntermediateDirectories: true)
        let sensitiveEntry = try StorageEntry.read(sensitive)
        precondition(CleanStorage.trashBlockReason(sensitiveEntry, home: root) == nil)
        for (relative, allowed) in [
            ("Library/Application Support/Code/CachedExtensionVSIXs", true),
            ("Library/Application Support/Code/CachedExtensionVSIXs/old.vsix", true),
            ("Library/Application Support/Code/User", true),
            ("Library/Application Support/Code/CachedExtensionVSIXs-backup", true),
            ("Library/Caches", true), ("Library/Caches/example", true),
            ("Library/Keychains", true), ("Library/Group Containers", true),
            (".config/example", true), (".ssh", true)
        ] {
            let url = root.appendingPathComponent(relative)
            try manager.createDirectory(at: url, withIntermediateDirectories: true)
            let entry = try StorageEntry.read(url)
            precondition((CleanStorage.trashBlockReason(entry, home: root) == nil) == allowed, relative)
        }
        for protectedPath in ["/", "/System", "/System/Library", "/Library", "/Library/Application Support",
                              "/usr/local", "/private/var", "/Users", "/Users/another-user", "/Volumes", "/Volumes/External",
                              "/System/Volumes/Data", "/System/Volumes/Data/Library", "/System/Volumes/Data/private/var",
                              "/System/Volumes/Data\(root.path)"] {
            var target = item
            target = StorageEntry(url: URL(fileURLWithPath: protectedPath), directory: true, symbolicLink: false,
                                  device: target.device, inode: target.inode, modified: target.modified, bytes: 0)
            precondition(CleanStorage.trashBlockReason(target, home: root) != nil, protectedPath)
        }
        let outsideHome = root.appendingPathComponent("outside-home.txt")
        try Data().write(to: outsideHome)
        let outsideEntry = try StorageEntry.read(outsideHome)
        precondition(CleanStorage.trashBlockReason(outsideEntry, home: folder) == nil)
        let alias = root.appendingPathComponent("alias")
        try manager.createSymbolicLink(atPath: alias.path, withDestinationPath: folder.path)
        let aliasedEntry = try StorageEntry.read(alias.appendingPathComponent("sample.txt"))
        precondition(CleanStorage.trashBlockReason(aliasedEntry, home: root) != nil)
        for index in 0..<20 {
            try Data().write(to: folder.appendingPathComponent("example-\(index)"))
        }
        let detailed = try CleanStorage.scan(root)
        guard let summary = detailed.entries.first(where: { $0.url.lastPathComponent == "Downloads" }) else {
            throw NSError(domain: "Missing Downloads: \(detailed.entries.map { $0.url.path })", code: 1)
        }
        precondition(summary.childExamples.count == 12)
        precondition(summary.childExamples.allSatisfy { $0.count <= 120 })
        do { _ = try CleanStorage.scan(alias); fatalError("Symlink root accepted") } catch {}
        try manager.removeItem(at: file)
        try manager.createDirectory(at: file, withIntermediateDirectories: false)
        do { try CleanStorage.validate(item); fatalError("Replaced target accepted") } catch {}
        let task = Task.detached { try CleanStorage.scan(root) }
        task.cancel()
        do { _ = try await task.value; fatalError("Cancelled scan completed") } catch is CancellationError {} catch { throw error }

        // Volume info & sort orders & large files
        if let vol = CleanStorage.volumeInfo(for: root) {
            precondition(vol.totalBytes > 0)
            precondition((0.0...1.0).contains(vol.usedFraction))
            precondition((0.0...1.0).contains(vol.purgeableFraction))
        }
        let byName = detailed.entries(in: folder, sortedBy: .name)
        precondition(byName.count == detailed.entries(in: folder, sortedBy: .largest).count)
        let bigFile = folder.appendingPathComponent("big.bin")
        try Data(repeating: 7, count: 65_536).write(to: bigFile)
        let bigScan = try CleanStorage.scan(root)
        precondition(bigScan.largeFiles(minBytes: 32_768).contains(where: { $0.url.lastPathComponent == "big.bin" }))
        let futureNow = Int64(Date().timeIntervalSince1970) + 40 * 86_400
        precondition(bigScan.staleLargeFiles(minBytes: 32_768, minAgeDays: 30, now: futureNow).contains(where: { $0.url.lastPathComponent == "big.bin" }))

        // Smart Sweeper: Dev artifacts, active-project protection, sibling verification, early pruning
        let ws = root.appendingPathComponent("Projects")
        let activeApp = ws.appendingPathComponent("active-web")
        let activeNodeModules = activeApp.appendingPathComponent("node_modules")
        let nestedNodeModules = activeNodeModules.appendingPathComponent("dep/node_modules")
        try manager.createDirectory(at: nestedNodeModules, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: activeApp.appendingPathComponent("package.json"))
        try Data(repeating: 1, count: 16_384).write(to: activeNodeModules.appendingPathComponent("bundle.js"))
        try Data(repeating: 2, count: 16_384).write(to: nestedNodeModules.appendingPathComponent("inner.js"))

        let staleRust = ws.appendingPathComponent("old-crate")
        let staleTarget = staleRust.appendingPathComponent("target")
        try manager.createDirectory(at: staleTarget, withIntermediateDirectories: true)
        let cargoToml = staleRust.appendingPathComponent("Cargo.toml")
        try Data("[package]".utf8).write(to: cargoToml)
        let staleBin = staleTarget.appendingPathComponent("app.bin")
        try Data(repeating: 3, count: 16_384).write(to: staleBin)
        let thirtyDaysAgo = Date().addingTimeInterval(-30 * 86_400)
        for p in [staleBin, staleTarget, cargoToml, staleRust] {
            try manager.setAttributes([.modificationDate: thirtyDaysAgo], ofItemAtPath: p.path)
        }

        // Orphan node_modules without package.json must be ignored
        let orphanDir = ws.appendingPathComponent("not-a-node-project/node_modules")
        try manager.createDirectory(at: orphanDir, withIntermediateDirectories: true)
        try Data(repeating: 4, count: 16_384).write(to: orphanDir.appendingPathComponent("data.bin"))

        let sweep = try CleanStorage.scanSweeps(
            home: root,
            customWorkspaces: [ws],
            includeDefaultWorkspaces: false,
            includeSystemTargets: false,
            staleDaysThreshold: 14,
            minBytes: 4096
        )
        precondition(sweep.items.count == 2, "Expected 2 dev artifacts (active node_modules + stale Rust target), got \(sweep.items.count)")
        let nodeHit = sweep.items.first(where: { $0.entry.url.path == activeNodeModules.path })
        let rustHit = sweep.items.first(where: { $0.entry.url.path == staleTarget.path })
        precondition(nodeHit != nil && nodeHit?.activeProject == true && nodeHit?.ecosystem == "Node.js")
        precondition(rustHit != nil && rustHit?.activeProject == false && rustHit?.ecosystem == "Rust" && (rustHit?.ageDays ?? 0) >= 29)
        precondition(!sweep.items.contains(where: { $0.entry.url.path == nestedNodeModules.path }), "Nested node_modules must be pruned")
        precondition(!sweep.items.contains(where: { $0.entry.url.path == orphanDir.path }), "Orphan node_modules without package.json must be skipped")

        let sweepTask = Task.detached {
            try CleanStorage.scanSweeps(home: root, customWorkspaces: [ws], includeDefaultWorkspaces: false, includeSystemTargets: false)
        }
        sweepTask.cancel()
        do { _ = try await sweepTask.value; fatalError("Cancelled sweep completed") } catch is CancellationError {} catch { throw error }

        // Multi-core bounded-depth scanTree: measures subtrees deeper than maxDepth accurately & collects deep large files
        let deepDir = root.appendingPathComponent("lvl1/lvl2/lvl3/lvl4")
        try manager.createDirectory(at: deepDir, withIntermediateDirectories: true)
        let deepBig = deepDir.appendingPathComponent("deep-large.bin")
        try Data(repeating: 9, count: 65_536).write(to: deepBig)
        let tree = try await CleanStorage.scanTree(root, maxDepth: 2, largeFileMinBytes: 32_768)
        precondition(!tree.truncated)
        let lvl1 = tree.entries.first(where: { $0.url.lastPathComponent == "lvl1" })
        precondition(lvl1 != nil && (lvl1?.bytes ?? 0) >= 65_536, "Depth-bounded scanTree must measure deep subtrees accurately")
        precondition(tree.largeFiles(minBytes: 32_768).contains(where: { $0.url.lastPathComponent == "deep-large.bin" }), "scanTree must collect deep large files")

        print("Clean Storage tests passed: scan, scanTree, getattrlistbulk, allocation, symlink, limits, metadata, protection, stale identity, volume info, sweeps, cancellation")
    }
}
