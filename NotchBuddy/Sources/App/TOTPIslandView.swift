import SwiftUI
import AppKit

@MainActor
final class TOTPVault: ObservableObject {
    static let shared = TOTPVault()
    private static let keychainKey = "coucou.totp.vault.v1"

    @Published private(set) var accounts: [TOTPAccount] = []
    private var loaded = false

    private init() {}

    func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        guard let raw = Keychain.load(key: Self.keychainKey),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([TOTPAccount].self, from: data) else {
            return
        }
        accounts = decoded
    }

    func add(_ account: TOTPAccount) {
        ensureLoaded()
        accounts.insert(account, at: 0)
        persist()
    }

    func remove(id: UUID) {
        ensureLoaded()
        accounts.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(accounts),
              let str = String(data: data, encoding: .utf8) else { return }
        _ = Keychain.save(key: Self.keychainKey, value: str)
    }

    /// Copies a 2FA code as concealed + transient so clipboard history (ClipKeeper) ignores it.
    static func copyCode(_ code: String) {
        let board = NSPasteboard.general
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(code, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        board.writeObjects([item])
    }
}

struct TOTPIslandView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case generate
        case saved

        var id: String { rawValue }
    }

    @ObservedObject var state: AppState
    @Environment(\.islandViewActive) private var active
    @ObservedObject private var vault = TOTPVault.shared

    @State private var activeTab: Tab = .generate
    @State private var searchQuery = ""
    @State private var copiedTag: String? = nil

    // Generator input & options
    @State private var secretInput = ""
    @State private var selectedDigits = 6
    @State private var selectedPeriod = 30
    @State private var selectedAlgorithm: TOTPAlgorithm = .sha1
    @State private var savedTag: String? = nil
    @State private var savingTag: String? = nil
    @State private var saveNameInput = ""
    @State private var resultPulse = false
    @FocusState private var inputFocused: Bool
    @FocusState private var saveNameFocused: Bool

    // Add account form state (Saved tab)
    @State private var showingAddForm = false
    @State private var addIssuer = ""
    @State private var addAccount = ""
    @State private var addSecret = ""
    @State private var addDigits = 6
    @State private var addPeriod = 30
    @State private var addAlgorithm: TOTPAlgorithm = .sha1
    @State private var addError: String? = nil

    private var filteredAccounts: [TOTPAccount] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return vault.accounts }
        return vault.accounts.filter {
            $0.issuer.lowercased().contains(q) || $0.account.lowercased().contains(q)
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: active ? 1.0 : 60.0)) { context in
            let now = context.date
            VStack(alignment: .leading, spacing: 8) {
                headerRow
                switch activeTab {
                case .generate:
                    generatorContent(now: now)
                case .saved:
                    savedContent(now: now)
                }
            }
            .font(.system(size: 11))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear {
            vault.ensureLoaded()
            if active && activeTab == .generate {
                focusInput()
            }
        }
        .onChange(of: active) { _, isNowActive in
            if isNowActive && activeTab == .generate {
                focusInput()
            }
        }
        .onChange(of: activeTab) { _, tab in
            if tab == .generate {
                focusInput()
            }
        }
    }

    private func focusPanel() {
        NSApp.windows.first(where: { $0 is IslandPanel })?.makeKey()
    }

    private func focusInput() {
        focusPanel()
        DispatchQueue.main.async {
            focusPanel()
            inputFocused = true
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 10) {
            Text("2FA / TOTP")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(hex: "#F5F6F8"))

            HStack(spacing: 2) {
                tabPill(title: "Generate", isSelected: activeTab == .generate) {
                    activeTab = .generate
                }
                tabPill(title: "Saved (\(vault.accounts.count))", isSelected: activeTab == .saved) {
                    activeTab = .saved
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.07))
            .clipShape(RoundedRectangle(cornerRadius: 7))

            Spacer(minLength: 4)

            if activeTab == .saved {
                Button {
                    focusPanel()
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showingAddForm.toggle()
                        addError = nil
                    }
                } label: {
                    Label(showingAddForm ? "Close" : "Add 2FA", systemImage: showingAddForm ? "xmark" : "plus")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.09))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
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

    // MARK: - Generator Tab (Input → Live Code Result)

    private func generatorContent(now: Date) -> some View {
        let trimmed = secretInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedItems = TOTPGenerator.parseLines(trimmed)
        let isURI = trimmed.lowercased().hasPrefix("otpauth://")
        let effDigits = (isURI && parsedItems.count == 1) ? parsedItems[0].digits : selectedDigits
        let effPeriod = (isURI && parsedItems.count == 1) ? parsedItems[0].period : selectedPeriod
        let effAlgo = (isURI && parsedItems.count == 1) ? parsedItems[0].algorithm : selectedAlgorithm

        return VStack(alignment: .leading, spacing: 8) {
            // Input Row
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "key.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(inputFocused ? Color(hex: "#60A5FA") : Color(hex: "#8E939C"))

                    TextField("Enter or paste 2FA / TOTP secret or otpauth://…", text: $secretInput, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...2)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                        .focused($inputFocused)
                        .writingToolsBehavior(.disabled)
                        .onChange(of: secretInput) { _, newValue in
                            if savingTag != nil { savingTag = nil }
                            syncOptionsIfURI(newValue)
                        }
                        .onSubmit {
                            handleGenerateAction(now: now, parsedItems: parsedItems, digits: effDigits, period: effPeriod, algo: effAlgo)
                        }

                    if !secretInput.isEmpty {
                        Button {
                            secretInput = ""
                            focusInput()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Color(hex: "#8E939C"))
                        }
                        .buttonStyle(.plain)
                        .help("Clear input")
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.07))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(inputFocused ? Color(hex: "#60A5FA").opacity(0.65) : Color.white.opacity(0.10), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .simultaneousGesture(TapGesture().onEnded { focusInput() })

                Button {
                    pasteFromClipboard()
                } label: {
                    Text("Paste")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.11))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(Color.white.opacity(0.10), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("Paste secret from clipboard")

                Button {
                    handleGenerateAction(now: now, parsedItems: parsedItems, digits: effDigits, period: effPeriod, algo: effAlgo)
                } label: {
                    Text("Generate")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(hex: "#0B0C0E"))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color(hex: "#60A5FA"))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("Generate 2FA code from input (or clipboard if empty)")
            }

            // Options Row (clean pill toggles, zero overlap)
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    optionPill(label: "6 digits", isSelected: effDigits == 6) {
                        selectedDigits = 6
                    }
                    optionPill(label: "8 digits", isSelected: effDigits == 8) {
                        selectedDigits = 8
                    }
                }
                .padding(2)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                HStack(spacing: 2) {
                    ForEach(TOTPAlgorithm.allCases) { algo in
                        optionPill(label: algo.rawValue, isSelected: effAlgo == algo) {
                            selectedAlgorithm = algo
                        }
                    }
                }
                .padding(2)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                Spacer(minLength: 4)

                Text(isURI ? "Detected from otpauth:// URI" : "\(effPeriod)s live code")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color(hex: "#8E939C"))
                    .lineLimit(1)
            }

            // Always-visible Result Area
            if parsedItems.count > 1 {
                multiResultList(items: parsedItems, now: now, defaultDigits: selectedDigits, defaultPeriod: selectedPeriod, defaultAlgo: selectedAlgorithm)
            } else if let item = parsedItems.first,
                      let liveCode = TOTPGenerator.code(secretBase32: item.secret, at: now, digits: effDigits, period: effPeriod, algorithm: effAlgo) {
                singleResultCard(
                    item: item,
                    code: liveCode,
                    digits: effDigits,
                    period: effPeriod,
                    algo: effAlgo,
                    now: now
                )
            } else {
                emptyOrErrorResultCard(hasInvalidInput: !trimmed.isEmpty, digits: effDigits)
            }
        }
    }

    private func optionPill(label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color(hex: "#F5F6F8") : Color(hex: "#8E939C"))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(isSelected ? Color.white.opacity(0.15) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 4.5))
        }
        .buttonStyle(.plain)
    }

    private func singleResultCard(
        item: ParsedTOTPInput,
        code: String,
        digits: Int,
        period: Int,
        algo: TOTPAlgorithm,
        now: Date
    ) -> some View {
        let rem = TOTPGenerator.remainingSeconds(at: now, period: period)
        let frac = TOTPGenerator.remainingFraction(at: now, period: period)
        let ringColor: Color = rem <= 3 ? Color(hex: "#F87171") : (rem <= 7 ? Color(hex: "#FBBF24") : Color(hex: "#60A5FA"))
        let isCopied = copiedTag == "gen-0"
        let isSaved = savedTag == "gen-0"
        let isSaving = savingTag == "gen-0"
        let subtitle = [item.issuer, item.account].filter { !$0.isEmpty }.joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(subtitle.isEmpty ? "2FA CODE RESULT" : subtitle.uppercased())
                            .font(.system(size: 9.5, weight: .semibold))
                            .tracking(0.5)
                            .foregroundStyle(Color(hex: "#9AA0AA"))
                            .lineLimit(1)

                        Text("· \(digits)d \(algo.rawValue)")
                            .font(.system(size: 9.5))
                            .foregroundStyle(Color(hex: "#6B7280"))
                    }

                    Button {
                        copy(code, tag: "gen-0")
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(isCopied ? "Copied ✓" : TOTPGenerator.formatted(code))
                                .font(.system(size: 30, weight: .bold, design: .monospaced))
                                .foregroundStyle(isCopied ? Color(hex: "#34D399") : Color(hex: "#F5F6F8"))
                                .monospacedDigit()
                            if !isCopied {
                                Text("Click to copy")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(Color(hex: "#6B7280"))
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Click to copy 2FA code")
                }

                Spacer(minLength: 8)

                countdownRing(remaining: rem, fraction: frac, color: ringColor, size: 36)

                VStack(spacing: 6) {
                    Button {
                        copy(code, tag: "gen-0")
                    } label: {
                        Label(isCopied ? "Copied" : "Copy Code", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isCopied ? Color(hex: "#0B0C0E") : Color(hex: "#F5F6F8"))
                            .frame(width: 96)
                            .padding(.vertical, 5)
                            .background(isCopied ? Color(hex: "#34D399") : Color.white.opacity(0.13))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)

                    Button {
                        beginSave(item: item, tag: "gen-0")
                    } label: {
                        Label(isSaved ? "Saved ✓" : (isSaving ? "Cancel" : "Save"), systemImage: isSaved ? "checkmark" : (isSaving ? "xmark" : "key"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(isSaved ? Color(hex: "#34D399") : Color(hex: "#C5CAD3"))
                            .frame(width: 96)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(isSaving ? 0.12 : 0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help("Save to macOS Keychain vault")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, isSaving ? 8 : 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            if isSaving {
                inlineSaveBar(item: item, digits: digits, period: period, algo: algo, tag: "gen-0")
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }

            // Bottom countdown progress strip
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.06))
                    Rectangle()
                        .fill(ringColor.opacity(0.85))
                        .frame(width: max(0, geo.size.width * frac))
                        .animation(.linear(duration: 0.9), value: frac)
                }
            }
            .frame(height: 3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(resultPulse ? 0.09 : 0.05))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(
                    isCopied
                        ? Color(hex: "#34D399").opacity(0.55)
                        : (resultPulse ? Color(hex: "#60A5FA").opacity(0.6) : Color.white.opacity(0.10)),
                    lineWidth: 1
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func multiResultList(
        items: [ParsedTOTPInput],
        now: Date,
        defaultDigits: Int,
        defaultPeriod: Int,
        defaultAlgo: TOTPAlgorithm
    ) -> some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    let digits = item.digits == 6 ? defaultDigits : item.digits
                    let period = item.period == 30 ? defaultPeriod : item.period
                    let algo = item.algorithm == .sha1 ? defaultAlgo : item.algorithm
                    let rawCode = TOTPGenerator.code(secretBase32: item.secret, at: now, digits: digits, period: period, algorithm: algo) ?? "------"
                    let rem = TOTPGenerator.remainingSeconds(at: now, period: period)
                    let frac = TOTPGenerator.remainingFraction(at: now, period: period)
                    let ringColor: Color = rem <= 3 ? Color(hex: "#F87171") : (rem <= 7 ? Color(hex: "#FBBF24") : Color(hex: "#60A5FA"))
                    let tag = "gen-\(idx)"
                    let isCopied = copiedTag == tag
                    let isSaved = savedTag == tag
                    let isSaving = savingTag == tag
                    let title = [item.issuer, item.account].filter { !$0.isEmpty }.joined(separator: " · ")

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            Button {
                                copy(rawCode, tag: tag)
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(title.isEmpty ? "2FA #\(idx + 1)" : title)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(Color(hex: "#F5F6F8"))
                                            .lineLimit(1)
                                        Text(String(item.secret.prefix(12)) + (item.secret.count > 12 ? "…" : ""))
                                            .font(.system(size: 9, design: .monospaced))
                                            .foregroundStyle(Color(hex: "#8E939C"))
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Text(isCopied ? "Copied ✓" : TOTPGenerator.formatted(rawCode))
                                        .font(.system(size: 17, weight: .bold, design: .monospaced))
                                        .foregroundStyle(isCopied ? Color(hex: "#34D399") : Color(hex: "#F5F6F8"))
                                        .monospacedDigit()
                                    countdownRing(remaining: rem, fraction: frac, color: ringColor)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                beginSave(item: item, tag: tag)
                            } label: {
                                Image(systemName: isSaved ? "checkmark" : (isSaving ? "xmark" : "key"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(isSaved ? Color(hex: "#34D399") : Color(hex: "#AEB4BE"))
                                    .frame(width: 24, height: 24)
                                    .background(Color.white.opacity(isSaving ? 0.12 : 0.06))
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                            .help("Save to Keychain vault")
                        }

                        if isSaving {
                            inlineSaveBar(item: item, digits: digits, period: period, algo: algo, tag: tag)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.white.opacity(isCopied ? 0.11 : 0.045))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isCopied ? Color(hex: "#34D399").opacity(0.45) : Color.white.opacity(0.08), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private func emptyOrErrorResultCard(hasInvalidInput: Bool, digits: Int) -> some View {
        VStack(spacing: 6) {
            Text(hasInvalidInput ? "INVALID 2FA / TOTP SECRET" : "2FA CODE RESULT")
                .font(.system(size: 9.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(hasInvalidInput ? Color(hex: "#F87171") : Color(hex: "#6B7280"))

            Text(digits == 8 ? "---- ----" : "--- ---")
                .font(.system(size: 28, weight: .bold, design: .monospaced))
                .foregroundStyle(hasInvalidInput ? Color(hex: "#F87171").opacity(0.45) : Color.white.opacity(0.18))
                .monospacedDigit()

            Text(
                hasInvalidInput
                    ? "Enter a valid Base32 key (A–Z, 2–7), otpauth://totp/ URI, or label|secret."
                    : "Enter or paste a 2FA secret key above — the live code appears here automatically."
            )
            .font(.system(size: 10.5))
            .foregroundStyle(hasInvalidInput ? Color(hex: "#FCA5A5") : Color(hex: "#8E939C"))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(0.035))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(hasInvalidInput ? Color(hex: "#F87171").opacity(0.40) : Color.white.opacity(0.07), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func pasteFromClipboard() {
        focusPanel()
        guard let raw = NSPasteboard.general.string(forType: .string) else { return }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        secretInput = cleaned
        syncOptionsIfURI(cleaned)
        triggerPulse()
    }

    private func syncOptionsIfURI(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("otpauth://"), let p = TOTPGenerator.parseInput(trimmed) {
            selectedDigits = p.digits
            selectedPeriod = p.period
            selectedAlgorithm = p.algorithm
        }
    }

    private func handleGenerateAction(
        now: Date,
        parsedItems: [ParsedTOTPInput],
        digits: Int,
        period: Int,
        algo: TOTPAlgorithm
    ) {
        focusPanel()
        if secretInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pasteFromClipboard()
            return
        }
        triggerPulse()
        if parsedItems.count == 1,
           let code = TOTPGenerator.code(secretBase32: parsedItems[0].secret, at: now, digits: digits, period: period, algorithm: algo) {
            copy(code, tag: "gen-0")
        }
    }

    private func triggerPulse() {
        withAnimation(.easeOut(duration: 0.14)) { resultPulse = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            withAnimation(.easeInOut(duration: 0.25)) { resultPulse = false }
        }
    }

    private func inlineSaveBar(
        item: ParsedTOTPInput,
        digits: Int,
        period: Int,
        algo: TOTPAlgorithm,
        tag: String
    ) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "tag")
                    .font(.system(size: 10))
                    .foregroundStyle(saveNameFocused ? Color(hex: "#60A5FA") : Color(hex: "#8E939C"))

                TextField("Name (optional, e.g. GitHub)", text: $saveNameInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: "#F5F6F8"))
                    .focused($saveNameFocused)
                    .writingToolsBehavior(.disabled)
                    .onSubmit {
                        confirmSave(item: item, digits: digits, period: period, algo: algo, tag: tag)
                    }
                    .onExitCommand {
                        cancelSave()
                    }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.07))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(saveNameFocused ? Color(hex: "#60A5FA").opacity(0.6) : Color.white.opacity(0.10), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .simultaneousGesture(TapGesture().onEnded {
                focusPanel()
                saveNameFocused = true
            })

            Button {
                confirmSave(item: item, digits: digits, period: period, algo: algo, tag: tag)
            } label: {
                Text("Confirm Save")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(hex: "#0B0C0E"))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(hex: "#34D399"))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("Save to Keychain (name can be left empty)")

            Button {
                cancelSave()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(hex: "#9AA0AA"))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("Cancel")
        }
    }

    private func beginSave(item: ParsedTOTPInput, tag: String) {
        if savingTag == tag {
            cancelSave()
            return
        }
        saveNameInput = !item.issuer.isEmpty ? item.issuer : item.account
        withAnimation(.easeInOut(duration: 0.16)) {
            savingTag = tag
        }
        focusPanel()
        DispatchQueue.main.async {
            focusPanel()
            saveNameFocused = true
        }
    }

    private func cancelSave() {
        withAnimation(.easeInOut(duration: 0.14)) {
            savingTag = nil
        }
        saveNameInput = ""
        saveNameFocused = false
    }

    private func confirmSave(item: ParsedTOTPInput, digits: Int, period: Int, algo: TOTPAlgorithm, tag: String) {
        let customName = saveNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedIssuer: String
        let resolvedAccount: String
        if !customName.isEmpty {
            resolvedIssuer = customName
            resolvedAccount = item.account == customName ? "" : item.account
        } else {
            resolvedIssuer = item.issuer.isEmpty ? "2FA Account" : item.issuer
            resolvedAccount = item.account
        }
        let acct = TOTPAccount(
            issuer: resolvedIssuer,
            account: resolvedAccount,
            secret: item.secret,
            digits: digits,
            period: period,
            algorithm: algo
        )
        vault.add(acct)
        withAnimation(.easeInOut(duration: 0.14)) {
            savingTag = nil
        }
        saveNameInput = ""
        saveNameFocused = false
        savedTag = tag
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            if savedTag == tag { savedTag = nil }
        }
    }

    // MARK: - Saved Vault Tab

    @ViewBuilder
    private func savedContent(now: Date) -> some View {
        if showingAddForm {
            addAccountForm(now: now)
        } else {
            if vault.accounts.count > 3 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#8E939C"))
                    TextField("Search 2FA accounts…", text: $searchQuery)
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
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .simultaneousGesture(TapGesture().onEnded { focusPanel() })
            }

            if filteredAccounts.isEmpty {
                VStack(spacing: 6) {
                    Text(vault.accounts.isEmpty
                         ? "No saved 2FA accounts yet. Click Add 2FA or save a secret from Generate (stored in macOS Keychain)."
                         : "No 2FA accounts match “\(searchQuery)”.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: "#8E939C"))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 4) {
                        ForEach(filteredAccounts) { acct in
                            accountRow(acct, now: now)
                        }
                    }
                }
            }
        }
    }

    private func accountRow(_ acct: TOTPAccount, now: Date) -> some View {
        let rawCode = TOTPGenerator.code(
            secretBase32: acct.secret,
            at: now,
            digits: acct.digits,
            period: acct.period,
            algorithm: acct.algorithm
        ) ?? "------"
        let formatted = TOTPGenerator.formatted(rawCode)
        let rem = TOTPGenerator.remainingSeconds(at: now, period: acct.period)
        let frac = TOTPGenerator.remainingFraction(at: now, period: acct.period)
        let isCopied = copiedTag == acct.id.uuidString
        let ringColor: Color = rem <= 3 ? Color(hex: "#F87171") : (rem <= 7 ? Color(hex: "#FBBF24") : Color(hex: "#60A5FA"))

        return HStack(spacing: 10) {
            Button {
                copy(rawCode, tag: acct.id.uuidString)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(acct.displayTitle)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(hex: "#F5F6F8"))
                            .lineLimit(1)
                        Text(acct.displaySubtitle)
                            .font(.system(size: 9))
                            .foregroundStyle(Color(hex: "#8E939C"))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(isCopied ? "Copied ✓" : formatted)
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .foregroundStyle(isCopied ? Color(hex: "#34D399") : Color(hex: "#F5F6F8"))
                        .monospacedDigit()

                    countdownRing(remaining: rem, fraction: frac, color: ringColor)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                vault.remove(id: acct.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: "#8E939C"))
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("Remove \(acct.displayTitle) from Keychain")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.white.opacity(isCopied ? 0.11 : 0.045))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isCopied ? Color(hex: "#34D399").opacity(0.45) : Color.white.opacity(0.07), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func addAccountForm(now: Date) -> some View {
        let parsed = TOTPGenerator.parseInput(addSecret)
        let previewCode: String? = parsed.flatMap {
            TOTPGenerator.code(
                secretBase32: $0.secret,
                at: now,
                digits: addDigits,
                period: addPeriod,
                algorithm: addAlgorithm
            )
        }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField("Issuer (e.g. GitHub)", text: $addIssuer)
                    .textFieldStyle(.roundedBorder)
                    .writingToolsBehavior(.disabled)
                TextField("Account / Email (optional)", text: $addAccount)
                    .textFieldStyle(.roundedBorder)
                    .writingToolsBehavior(.disabled)
            }

            HStack(spacing: 6) {
                TextField("Base32 Secret or otpauth://totp/… URI", text: $addSecret)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
                    .writingToolsBehavior(.disabled)
                    .onChange(of: addSecret) { _, newValue in
                        if newValue.lowercased().hasPrefix("otpauth://"),
                           let p = TOTPGenerator.parseInput(newValue) {
                            if !p.issuer.isEmpty { addIssuer = p.issuer }
                            if !p.account.isEmpty { addAccount = p.account }
                            addDigits = p.digits
                            addPeriod = p.period
                            addAlgorithm = p.algorithm
                        }
                    }
                Button("Paste") {
                    focusPanel()
                    if let s = NSPasteboard.general.string(forType: .string) {
                        addSecret = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            }

            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    optionPill(label: "6d", isSelected: addDigits == 6) { addDigits = 6 }
                    optionPill(label: "8d", isSelected: addDigits == 8) { addDigits = 8 }
                }
                .padding(2)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                HStack(spacing: 2) {
                    ForEach(TOTPAlgorithm.allCases) { a in
                        optionPill(label: a.rawValue, isSelected: addAlgorithm == a) { addAlgorithm = a }
                    }
                }
                .padding(2)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                Spacer()

                if let code = previewCode {
                    Text("Live: \(TOTPGenerator.formatted(code))")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(hex: "#34D399"))
                } else if !addSecret.isEmpty {
                    Text("Invalid Base32 / URI")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#F87171"))
                }

                Button("Save") {
                    guard let p = TOTPGenerator.parseInput(addSecret) else {
                        addError = "Enter a valid Base32 secret or otpauth://totp/ URI."
                        return
                    }
                    let acct = TOTPAccount(
                        issuer: addIssuer.isEmpty ? p.issuer : addIssuer,
                        account: addAccount.isEmpty ? p.account : addAccount,
                        secret: p.secret,
                        digits: addDigits,
                        period: addPeriod,
                        algorithm: addAlgorithm
                    )
                    vault.add(acct)
                    addIssuer = ""
                    addAccount = ""
                    addSecret = ""
                    addDigits = 6
                    addPeriod = 30
                    addAlgorithm = .sha1
                    addError = nil
                    showingAddForm = false
                }
                .disabled(parsed == nil)
            }

            if let addError {
                Text(addError)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: "#F87171"))
            }
        }
        .padding(10)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .simultaneousGesture(TapGesture().onEnded { focusPanel() })
    }

    private func countdownRing(remaining: Int, fraction: Double, color: Color, size: CGFloat = 24) -> some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.10), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.9), value: fraction)
            Text("\(remaining)")
                .font(.system(size: size > 30 ? 11 : (size > 26 ? 10 : 8.5), weight: .semibold, design: .monospaced))
                .foregroundStyle(color)
                .monospacedDigit()
        }
        .frame(width: size, height: size)
    }

    private func copy(_ code: String, tag: String) {
        TOTPVault.copyCode(code)
        copiedTag = tag
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if copiedTag == tag { copiedTag = nil }
        }
    }
}
