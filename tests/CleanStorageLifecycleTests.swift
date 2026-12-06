import Foundation

@main
struct CleanStorageLifecycleTests {
    @MainActor
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("example.txt")
        try Data("fixture".utf8).write(to: file)

        let owner = CleanStorageModel()
        var visibleModel: CleanStorageModel? = owner
        visibleModel?.scan(root)
        precondition(owner.scanning)
        visibleModel = nil
        let deadline = Date().addingTimeInterval(5)
        while owner.scanning && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        visibleModel = owner
        precondition(visibleModel?.scanning == false)
        precondition(visibleModel?.root == root)
        precondition(visibleModel?.result?.entries.count == 1)
        precondition(visibleModel?.result?.entries.first?.url.lastPathComponent == "nested")
        let parentBytes = owner.entries[0].bytes
        try FileManager.default.removeItem(at: file)
        owner.open(folder)
        precondition(!owner.scanning)
        precondition(owner.entries.count == 1, "Navigation must use snapshot, not changed disk")
        precondition(owner.entries[0].url.path == file.path)
        precondition(owner.entries[0].bytes <= parentBytes)
        owner.back()
        precondition(owner.root.path == root.path)
        precondition(owner.entries[0].bytes == parentBytes)
        precondition(!owner.canGoBack)

        owner.scan(root)
        owner.cancel()
        try await Task.sleep(for: .milliseconds(100))
        precondition(!owner.scanning)
        precondition(owner.message.contains("cancelled"))

        owner.scanSweeps(customWorkspaces: [root])
        owner.cancelSweep()
        try await Task.sleep(for: .milliseconds(100))
        precondition(!owner.sweepScanning)
        precondition(owner.sweepMessage.contains("cancelled"))

        owner.sortOrder = .oldest
        precondition(owner.sortOrder == .oldest)
        print("Clean Storage lifecycle: retained scan results, sweeps, and explicit cancellation passed")
    }
}
