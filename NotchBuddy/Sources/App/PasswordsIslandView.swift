#if !APPSTORE
import SwiftUI
import AppKit
import LocalAuthentication

@MainActor
final class PasswordVault: ObservableObject {
    static let shared = PasswordVault()
    private static let keychainKey = "coucou.password.vault.v1"
    private static let lockEnabledKey = "coucou.password.lockEnabled.v1"

    @Published private(set) var entries: [PasswordEntry] = []
    @Published var lockEnabled: Bool {
        didSet {
            UserDefaults.standard.set(lockEnabled, forKey: Self.lockEnabledKey)
            if !lockEnabled {
                isUnlocked = true
                authError = nil
            }
        }
    }
    @Published private(set) var isUnlocked: Bool
    @Published private(set) var authError: String? = nil

    private var loaded = false

    private init() {
        let locked = UserDefaults.standard.bool(forKey: Self.lockEnabledKey)
        lockEnabled = locked
        isUnlocked = !locked
    }

    func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        guard let raw = Keychain.load(key: Self.keychainKey),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([PasswordEntry].self, from: data) else {
            return
        }
        entries = decoded
    }

    func add(_ entry: PasswordEntry) {
        ensureLoaded()
        entries.insert(entry, at: 0)
        persist()
    }

    func remove(id: UUID) {
        ensureLoaded()
        entries.removeAll { $0.id == id }
        persist()
    }

    func lockIfEnabled() {
        guard lockEnabled else { return }
        isUnlocked = false
        authError = nil
    }

    func authenticate() {
        authError = nil
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        var err: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            authError = err?.localizedDescription ?? "macOS authentication is unavailable."
            return
        }
        context.evaluatePolicy(
            .deviceOwnerAuthentication,
            localizedReason: "Unlock your Coucou Password Vault"
        ) { success, evalError in
            let message = evalError?.localizedDescription
            Task { @MainActor in
                if success {
                    self.isUnlocked = true
                    self.authError = nil
                } else if let message {
                    self.authError = message
                }
            }
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(entries),
              let str = String(data: data, encoding: .utf8) else { return }
        _ = Keychain.save(key: Self.keychainKey, value: str)
    }

    /// Copies a password as concealed + transient so Copies (ClipKeeper) ignores it.
    static func copySecret(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        board.writeObjects([item])
    }

    static func copyPlain(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }
}

struct PasswordsIslandView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case generate
        case vault

        var id: String { rawValue }
    }

    @ObservedObject var state: AppState
    @Environment(\.islandViewActive) private var active
    @ObservedObject private var vault = PasswordVault.shared

    @State private var activeTab: Tab = .generate
    @State private var copiedTag: String? = nil

    // Generator state
    @State private var options = PasswordGeneratorOptions()
    @State private var generatedPassword = PasswordGenerator.generate()
    @State private var showingQuickSave = false
    @State private var quickTitle = ""
    @State private var quickUsername = ""
    @State private var quickSavedFeedback = false
    @FocusState private var quickTitleFocused: Bool

    // Vault state
    @State private var searchQuery = ""
    @State private var revealedIds: Set<UUID> = []
    @State private var showingAddForm = false
    @State private var addTitle = ""
    @State private var addUsername = ""
    @State private var addPassword = ""
    @State private var addURL = ""
    @State private var addNotes = ""

    private var filteredEntries: [PasswordEntry] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return vault.entries }
        return vault.entries.filter {
            $0.title.lowercased().contains(q)
                || $0.username.lowercased().contains(q)
                || $0.url.lowercased().contains(q)
                || $0.notes.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerRow
            switch activeTab {
            case .generate:
                generatorTab
            case .vault:
                vaultTab
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            vault.ensureLoaded()
            if active { focusPanel() }
        }
        .onChange(of: active) { _, nowActive in
            if nowActive {
                focusPanel()
            } else {
                revealedIds.removeAll()
                vault.lockIfEnabled()
            }
        }
        .onChange(of: state.mode) { _, newMode in
            if newMode != .expanded {
                revealedIds.removeAll()
                vault.lockIfEnabled()
            }
        }
    }

    private func focusPanel() {
        NSApp.windows.first(where: { $0 is IslandPanel })?.makeKey()
    }

    private func regenerate() {
        generatedPassword = PasswordGenerator.generate(options: options)
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 10) {
            Text("Passwords")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(hex: "#F5F6F8"))

            HStack(spacing: 2) {
                tabPill(title: "Generate", isSelected: activeTab == .generate) {
                    activeTab = .generate
                }
                tabPill(title: "Vault (\(vault.entries.count))", isSelected: activeTab == .vault) {
                    activeTab = .vault
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.07))
            .clipShape(RoundedRectangle(cornerRadius: 7))

            Spacer(minLength: 4)

            if activeTab == .vault && vault.isUnlocked {
                Button {
                    focusPanel()
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showingAddForm.toggle()
                        if showingAddForm && addPassword.isEmpty {
                            addPassword = PasswordGenerator.generate(options: options)
                        }
                    }
                } label: {
                    Label(showingAddForm ? "Close" : "Add", systemImage: showingAddForm ? "xmark" : "plus")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.09))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }

            if vault.lockEnabled && vault.isUnlocked {
                Button {
                    revealedIds.removeAll()
                    vault.lockIfEnabled()
                } label: {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#FBBF24"))
                        .frame(width: 22, height: 22)
                        .background(Color(hex: "#FBBF24").opacity(0.14))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help("Lock Vault now")
            }

            Toggle("Lock", isOn: $vault.lockEnabled)
                .toggleStyle(.checkbox)
                .font(.system(size: 10))
                .foregroundStyle(Color(hex: "#C5CAD3"))
                .help("Require Touch ID or macOS password to view Vault")
        }
    }

    private func tabPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color(hex: "#F5F6F8") : Color(hex: "#9AA0AA"))
                .padding(.horizontal, 10)
                .padding(.vertical, 3.5)
                .background(isSelected ? Color.white.opacity(0.16) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 1: Password Generator

    private var generatorTab: some View {
        let bits = PasswordGenerator.entropyBits(for: generatedPassword, options: options)
        let strength = PasswordGenerator.strength(entropyBits: bits)
        let strengthColor: Color = switch strength {
        case .weak: Color(hex: "#F87171")
        case .fair: Color(hex: "#FBBF24")
        case .strong: Color(hex: "#60A5FA")
        case .veryStrong: Color(hex: "#34D399")
        }
        let isCopied = copiedTag == "gen-pw"

        return VStack(alignment: .leading, spacing: 8) {
            // Generated password hero box
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        copySecret(generatedPassword, tag: "gen-pw")
                    } label: {
                        Text(isCopied ? "Copied securely ✓" : generatedPassword)
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                            .foregroundStyle(isCopied ? Color(hex: "#34D399") : Color(hex: "#F5F6F8"))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Click to copy password (hidden from Copies history)")

                    HStack(spacing: 5) {
                        Button {
                            regenerate()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(hex: "#F5F6F8"))
                                .frame(width: 28, height: 28)
                                .background(Color.white.opacity(0.10))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .help("Generate new password")

                        Button {
                            copySecret(generatedPassword, tag: "gen-pw")
                        } label: {
                            Label(isCopied ? "Copied" : "Copy", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Color(hex: "#0B0C0E"))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(isCopied ? Color(hex: "#34D399") : Color(hex: "#60A5FA"))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)

                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showingQuickSave.toggle()
                            }
                            if showingQuickSave {
                                focusPanel()
                                DispatchQueue.main.async {
                                    focusPanel()
                                    quickTitleFocused = true
                                }
                            }
                        } label: {
                            Label(quickSavedFeedback ? "Saved ✓" : (showingQuickSave ? "Cancel" : "Save"), systemImage: quickSavedFeedback ? "checkmark" : (showingQuickSave ? "xmark" : "key"))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(quickSavedFeedback ? Color(hex: "#34D399") : Color(hex: "#F5F6F8"))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(showingQuickSave ? 0.14 : 0.08))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .help("Save generated password to Vault")
                    }
                }

                HStack(spacing: 8) {
                    Text(strength.rawValue)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(strengthColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(strengthColor.opacity(0.15))
                        .clipShape(Capsule())
                    Text("\(Int(bits.rounded())) bits entropy")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(Color(hex: "#8E939C"))
                    Spacer()
                    Text("Concealed clipboard copy")
                        .font(.system(size: 9))
                        .foregroundStyle(Color(hex: "#6B7280"))
                }

                if showingQuickSave {
                    HStack(spacing: 6) {
                        miniInputField("Name / Site (optional, e.g. GitHub)", text: $quickTitle)
                            .focused($quickTitleFocused)
                            .onSubmit { saveQuickPassword() }
                        miniInputField("Username / Email (optional)", text: $quickUsername)
                            .onSubmit { saveQuickPassword() }
                        Button {
                            saveQuickPassword()
                        } label: {
                            Text("Confirm")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Color(hex: "#0B0C0E"))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color(hex: "#34D399"))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(11)
            .background(Color.white.opacity(0.05))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isCopied ? Color(hex: "#34D399").opacity(0.5) : Color.white.opacity(0.09), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // Length slider + character class toggles
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 10) {
                    Text("Length")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color(hex: "#AEB4BE"))
                    Slider(
                        value: Binding(
                            get: { Double(options.length) },
                            set: {
                                options.length = Int($0.rounded())
                                regenerate()
                            }
                        ),
                        in: 8...64,
                        step: 1
                    )
                    Text("\(options.length)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                        .frame(width: 24, alignment: .trailing)
                }

                HStack(spacing: 6) {
                    charToggle("A–Z", isOn: $options.uppercase)
                    charToggle("a–z", isOn: $options.lowercase)
                    charToggle("0–9", isOn: $options.numbers)
                    charToggle("!@#$", isOn: $options.symbols)
                    charToggle("No 0O1lI", isOn: $options.excludeAmbiguous)
                    Spacer(minLength: 0)
                }
            }
            .padding(10)
            .background(Color.white.opacity(0.035))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.07), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private func charToggle(_ label: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
            regenerate()
        } label: {
            Text(label)
                .font(.system(size: 10, weight: isOn.wrappedValue ? .semibold : .medium, design: .monospaced))
                .foregroundStyle(isOn.wrappedValue ? Color(hex: "#F5F6F8") : Color(hex: "#8E939C"))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(isOn.wrappedValue ? Color(hex: "#60A5FA").opacity(0.22) : Color.white.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isOn.wrappedValue ? Color(hex: "#60A5FA").opacity(0.55) : Color.white.opacity(0.07), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private func saveQuickPassword() {
        let entry = PasswordEntry(
            title: quickTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Generated Password" : quickTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            username: quickUsername.trimmingCharacters(in: .whitespacesAndNewlines),
            password: generatedPassword
        )
        vault.add(entry)
        quickTitle = ""
        quickUsername = ""
        withAnimation(.easeInOut(duration: 0.14)) { showingQuickSave = false }
        quickSavedFeedback = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { quickSavedFeedback = false }
    }

    // MARK: - Tab 2: Password Vault (Keychain)

    @ViewBuilder
    private var vaultTab: some View {
        if vault.lockEnabled && !vault.isUnlocked {
            VStack(spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color(hex: "#60A5FA"))
                Text("Password Vault is Locked")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color(hex: "#F5F6F8"))
                Button {
                    vault.authenticate()
                } label: {
                    Label("Unlock with Touch ID / Password", systemImage: "touchid")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(hex: "#0B0C0E"))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color(hex: "#60A5FA"))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)

                if let err = vault.authError {
                    Text(err)
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#F87171"))
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(0.03))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.07), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        } else if showingAddForm {
            addVaultForm
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if vault.entries.count > 2 {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(hex: "#8E939C"))
                        TextField("Search site, username, URL…", text: $searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11))
                            .writingToolsBehavior(.disabled)
                        if !searchQuery.isEmpty {
                            Button { searchQuery = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color(hex: "#8E939C"))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(Color.white.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .simultaneousGesture(TapGesture().onEnded { focusPanel() })
                }

                if filteredEntries.isEmpty {
                    Text(
                        vault.entries.isEmpty
                            ? "No saved passwords yet. Click Add or save one directly from Generate (stored in macOS Keychain)."
                            : "No passwords match “\(searchQuery)”."
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: "#8E939C"))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 5) {
                            ForEach(filteredEntries) { entry in
                                vaultRow(entry)
                            }
                        }
                    }
                }
            }
        }
    }

    private func vaultRow(_ entry: PasswordEntry) -> some View {
        let revealed = revealedIds.contains(entry.id)
        let pwTag = "pw-\(entry.id.uuidString)"
        let userTag = "usr-\(entry.id.uuidString)"
        let pwCopied = copiedTag == pwTag
        let usrCopied = copiedTag == userTag

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.displayTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                        .lineLimit(1)
                    if !entry.username.isEmpty {
                        Text("· \(entry.username)")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(hex: "#8E939C"))
                            .lineLimit(1)
                    }
                }
                Text(revealed ? entry.password : String(repeating: "•", count: min(16, max(8, entry.password.count))))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(revealed ? Color(hex: "#34D399") : Color(hex: "#9AA0AA"))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if !entry.username.isEmpty {
                Button {
                    copyPlain(entry.username, tag: userTag)
                } label: {
                    Text(usrCopied ? "Copied" : "User")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(usrCopied ? Color(hex: "#34D399") : Color(hex: "#C5CAD3"))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help("Copy username")
            }

            Button {
                copySecret(entry.password, tag: pwTag)
            } label: {
                Label(pwCopied ? "Copied" : "Pass", systemImage: pwCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(pwCopied ? Color(hex: "#0B0C0E") : Color(hex: "#F5F6F8"))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(pwCopied ? Color(hex: "#34D399") : Color(hex: "#60A5FA").opacity(0.24))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("Copy password (concealed from Copies)")

            Button {
                if revealed { revealedIds.remove(entry.id) } else { revealedIds.insert(entry.id) }
            } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: "#AEB4BE"))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help(revealed ? "Hide password" : "Reveal password")

            Button {
                vault.remove(id: entry.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: "#8E939C"))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("Remove from Keychain")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.white.opacity(pwCopied ? 0.10 : 0.045))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(pwCopied ? Color(hex: "#34D399").opacity(0.45) : Color.white.opacity(0.07), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var addVaultForm: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                miniInputField("Name / Site (e.g. GitHub)", text: $addTitle)
                miniInputField("Username / Email (optional)", text: $addUsername)
            }
            HStack(spacing: 6) {
                miniInputField("Password", text: $addPassword, monospaced: true)
                Button {
                    addPassword = PasswordGenerator.generate(options: options)
                } label: {
                    Label("Gen", systemImage: "die.face.5")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("Generate strong password")
            }
            HStack(spacing: 6) {
                miniInputField("URL (optional)", text: $addURL)
                miniInputField("Notes (optional)", text: $addNotes)
            }
            HStack {
                Text("Saved securely in macOS Keychain")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color(hex: "#6B7280"))
                Spacer()
                Button("Save to Vault") {
                    guard !addPassword.isEmpty else { return }
                    let entry = PasswordEntry(
                        title: addTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                        username: addUsername.trimmingCharacters(in: .whitespacesAndNewlines),
                        password: addPassword,
                        url: addURL.trimmingCharacters(in: .whitespacesAndNewlines),
                        notes: addNotes.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    vault.add(entry)
                    addTitle = ""
                    addUsername = ""
                    addPassword = ""
                    addURL = ""
                    addNotes = ""
                    showingAddForm = false
                }
                .disabled(addPassword.isEmpty)
            }
        }
        .padding(10)
        .background(Color.white.opacity(0.04))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.08), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .simultaneousGesture(TapGesture().onEnded { focusPanel() })
    }

    private func miniInputField(_ placeholder: String, text: Binding<String>, monospaced: Bool = false) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(monospaced ? .system(size: 11, design: .monospaced) : .system(size: 11))
            .foregroundStyle(Color(hex: "#F5F6F8"))
            .writingToolsBehavior(.disabled)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.07))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.09), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .simultaneousGesture(TapGesture().onEnded { focusPanel() })
    }

    private func copySecret(_ text: String, tag: String) {
        PasswordVault.copySecret(text)
        copiedTag = tag
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if copiedTag == tag { copiedTag = nil }
        }
    }

    private func copyPlain(_ text: String, tag: String) {
        PasswordVault.copyPlain(text)
        copiedTag = tag
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if copiedTag == tag { copiedTag = nil }
        }
    }
}
#endif
