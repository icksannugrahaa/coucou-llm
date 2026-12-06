import AppKit

@main
struct CleanStorageNativeTests {
    @MainActor
    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 400, height: 240),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        let manager = FileManager.default
        let root = manager.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
            .appendingPathComponent("coucou-native-test-\(UUID())")
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let file = root.appendingPathComponent("fixture.txt")
        try Data("private contents must not be sent".utf8).write(to: file)
        let entry = try StorageEntry.read(file)

        func confirm(_ affirmative: Bool) async -> Bool {
            let alert = NSAlert()
            alert.messageText = "Coucou fixture integration test"
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Confirm")
            var calls = 0
            let result = await withCheckedContinuation { continuation in
                StorageConfirmation.present(alert, on: window) { confirmed in
                    calls += 1
                    continuation.resume(returning: confirmed)
                }
                precondition(window.attachedSheet != nil, "Real AppKit sheet must be attached")
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(100))
                    alert.buttons[affirmative ? 1 : 0].performClick(nil)
                }
            }
            precondition(calls == 1)
            return result
        }

        let cancelled = await confirm(false)
        precondition(!cancelled && manager.fileExists(atPath: file.path))
        var sent: String?
        if await confirm(false) { sent = CleanStorage.metadata(entry) }
        precondition(sent == nil, "Cancel must not send metadata")
        if await confirm(true) { sent = CleanStorage.metadata(entry) }
        precondition(sent?.contains("contentsRead") == true)
        precondition(sent?.contains("private contents must not be sent") == false)
        if await confirm(true) {
            guard let destination = try CleanStorage.moveToTrash(entry) else {
                fatalError("Trash destination required to restore fixture")
            }
            precondition(!manager.fileExists(atPath: file.path))
            try manager.moveItem(at: destination, to: file)
        }
        let stale = try StorageEntry.read(file)
        try manager.removeItem(at: file)
        try manager.createDirectory(at: file, withIntermediateDirectories: false)
        do { _ = try CleanStorage.moveToTrash(stale); fatalError("Stale identity accepted") } catch {}
        precondition(manager.fileExists(atPath: file.path))
        print("Native AppKit sheets: Cancel/confirm, mock metadata consent, fixture Trash/restore and stale rejection passed")
    }
}
