import Foundation

@main
struct CleanStorageBenchmark {
    static func main() throws {
        let count = Int(CommandLine.arguments.dropFirst().first ?? "20000") ?? 20000
        precondition((1...200000).contains(count))
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("coucou-benchmark-\(UUID())")
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        for index in 0..<count {
            // One wide directory exercises streaming enumeration without a preloaded URL array.
            try Data().write(to: root.appendingPathComponent("fixture-\(index)"))
        }
        let before = CleanStorage.residentBytes()
        let start = Date()
        let snapshot = try CleanStorage.scan(root)
        print("scan items=\(snapshot.visited) seconds=\(String(format: "%.3f", Date().timeIntervalSince(start))) rssBeforeMiB=\(before / 1048576) rssAfterMiB=\(CleanStorage.residentBytes() / 1048576) partial=\(snapshot.truncated)")
        precondition(snapshot.visited == count && !snapshot.truncated)
        let bounded = try CleanStorage.scan(root, memoryBudget: 1024 * 1024)
        precondition(bounded.truncated && bounded.visited < count)
        precondition(bounded.nodes[root.path]?.incomplete == true)
        print("1MiB bookkeeping budget: stopped at \(bounded.visited) items; partial root marked")
    }
}
