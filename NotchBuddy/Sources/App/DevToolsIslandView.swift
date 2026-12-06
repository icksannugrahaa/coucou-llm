#if !APPSTORE
import SwiftUI
import AppKit

struct DevToolsIslandView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case json
        case timestamp
        case color

        var id: String { rawValue }
        var title: String {
            switch self {
            case .json: "JSON"
            case .timestamp: "Timestamp"
            case .color: "Color"
            }
        }
    }

    @ObservedObject var state: AppState
    @Environment(\.islandViewActive) private var active

    @State private var activeTab: Tab = .json
    @State private var copiedTag: String? = nil

    // JSON tab state
    @State private var jsonInput = ""
    @State private var jsonStatus: String? = nil
    @State private var jsonIsError = false

    // Timestamp tab state
    @State private var tsInput = ""
    @State private var diffStartInput = ""
    @State private var diffEndInput = ""

    // Color tab state
    @State private var currentColor = DevToolsColor(r: 0.376, g: 0.647, b: 0.980) // #60A5FA
    @State private var hexInput = "#60A5FA"
    @State private var recentColors: [String] = []

    private static let colorHistoryKey = "coucou.devtools.colorHistory.v1"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerRow
            switch activeTab {
            case .json:
                jsonTab
            case .timestamp:
                timestampTab
            case .color:
                colorTab
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            loadColorHistory()
            if active { focusPanel() }
        }
        .onChange(of: active) { _, nowActive in
            if nowActive { focusPanel() }
        }
    }

    private func focusPanel() {
        NSApp.windows.first(where: { $0 is IslandPanel })?.makeKey()
    }

    private func copyText(_ text: String, tag: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        copiedTag = tag
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if copiedTag == tag { copiedTag = nil }
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 10) {
            Text("Dev Tools")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(hex: "#F5F6F8"))

            HStack(spacing: 2) {
                ForEach(Tab.allCases) { tab in
                    Button {
                        activeTab = tab
                        focusPanel()
                    } label: {
                        Text(tab.title)
                            .font(.system(size: 10.5, weight: activeTab == tab ? .semibold : .medium))
                            .foregroundStyle(activeTab == tab ? Color(hex: "#F5F6F8") : Color(hex: "#9AA0AA"))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3.5)
                            .background(activeTab == tab ? Color.white.opacity(0.16) : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.07))
            .clipShape(RoundedRectangle(cornerRadius: 7))

            Spacer(minLength: 4)

            if activeTab == .timestamp {
                TimelineView(.periodic(from: .now, by: active ? 1.0 : 60.0)) { ctx in
                    let sec = String(DevToolsTimestamp.unixSeconds(ctx.date))
                    Button {
                        copyText(sec, tag: "now-sec")
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: copiedTag == "now-sec" ? "checkmark" : "clock")
                                .font(.system(size: 9.5))
                            Text(copiedTag == "now-sec" ? "Copied ✓" : "Now: \(sec)")
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                        }
                        .foregroundStyle(copiedTag == "now-sec" ? Color(hex: "#34D399") : Color(hex: "#C5CAD3"))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help("Click to copy current Unix timestamp (seconds)")
                }
            }
        }
    }

    // MARK: - Tab 1: JSON Prettify / Minify

    private var jsonTab: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                actionButton("Paste", icon: "doc.on.clipboard") {
                    focusPanel()
                    if let str = NSPasteboard.general.string(forType: .string) {
                        jsonInput = str
                        formatJSON(pretty: true)
                    }
                }
                actionButton("Prettify", icon: "text.alignleft", accent: true) {
                    formatJSON(pretty: true)
                }
                actionButton("Minify", icon: "arrow.left.and.right.square") {
                    formatJSON(pretty: false)
                }
                actionButton(copiedTag == "json" ? "Copied ✓" : "Copy", icon: copiedTag == "json" ? "checkmark" : "doc.on.doc", success: copiedTag == "json") {
                    guard !jsonInput.isEmpty else { return }
                    copyText(jsonInput, tag: "json")
                }
                if !jsonInput.isEmpty {
                    actionButton("Clear", icon: "xmark") {
                        jsonInput = ""
                        jsonStatus = nil
                        jsonIsError = false
                    }
                }

                Spacer(minLength: 4)

                if let status = jsonStatus {
                    Text(status)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(jsonIsError ? Color(hex: "#F87171") : Color(hex: "#34D399"))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $jsonInput)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color(hex: "#F5F6F8"))
                    .scrollContentBackground(.hidden)
                    .writingToolsBehavior(.disabled)
                    .padding(6)

                if jsonInput.isEmpty {
                    Text("Paste or type JSON here, then click Prettify or Minify…")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color(hex: "#6B7280"))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(0.05))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(jsonIsError ? Color(hex: "#F87171").opacity(0.45) : Color.white.opacity(0.09), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .simultaneousGesture(TapGesture().onEnded { focusPanel() })
        }
    }

    private func formatJSON(pretty: Bool) {
        switch DevToolsJSON.format(jsonInput, pretty: pretty) {
        case .valid(let output, let summary):
            jsonInput = output
            jsonStatus = summary
            jsonIsError = false
        case .invalid(let msg):
            jsonStatus = msg
            jsonIsError = true
        }
    }

    // MARK: - Tab 2: Unix Timestamp & Days Between

    private var timestampTab: some View {
        let converted = DevToolsTimestamp.parse(tsInput)
        let startDate = DevToolsTimestamp.parse(diffStartInput)
        let endDate = DevToolsTimestamp.parse(diffEndInput)
        let diff = (startDate != nil && endDate != nil) ? DevToolsTimestamp.diff(from: startDate!, to: endDate!) : nil

        return VStack(alignment: .leading, spacing: 8) {
            // Section A: Single Timestamp ↔ Date (WIB / UTC)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("CONVERT")
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(Color(hex: "#8E939C"))

                    HStack(spacing: 4) {
                        TextField("Unix timestamp (s/ms) or YYYY-MM-DD HH:mm:ss", text: $tsInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Color(hex: "#F5F6F8"))
                            .writingToolsBehavior(.disabled)
                        if !tsInput.isEmpty {
                            Button { tsInput = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color(hex: "#6B7280"))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(Color.white.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .simultaneousGesture(TapGesture().onEnded { focusPanel() })

                    actionButton("Now", icon: "clock") {
                        tsInput = String(DevToolsTimestamp.unixSeconds(Date()))
                    }
                    actionButton("Paste", icon: "doc.on.clipboard") {
                        if let s = NSPasteboard.general.string(forType: .string) {
                            tsInput = s.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                }

                if let d = converted {
                    let wib = DevToolsTimestamp.formatWIB(d)
                    let utc = DevToolsTimestamp.formatUTC(d)
                    let sec = String(DevToolsTimestamp.unixSeconds(d))
                    let ms = String(DevToolsTimestamp.unixMillis(d))
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 5) {
                        copyValueChip(label: "WIB", value: wib, tag: "ts-wib")
                        copyValueChip(label: "UTC", value: utc, tag: "ts-utc")
                        copyValueChip(label: "Unix (s)", value: sec, tag: "ts-sec")
                        copyValueChip(label: "Unix (ms)", value: ms, tag: "ts-ms")
                    }
                } else if !tsInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Unrecognized timestamp or date format.")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#F87171"))
                } else {
                    Text("Enter a Unix timestamp (10 or 13 digits) or date string, or click Now.")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#6B7280"))
                }
            }
            .padding(9)
            .background(Color.white.opacity(0.04))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.08), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            // Section B: Days Between Timestamps
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("DAYS BETWEEN TIMESTAMPS")
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(Color(hex: "#8E939C"))
                    Spacer()
                    if let diff {
                        Button {
                            copyText(diff.headline, tag: "ts-diff")
                        } label: {
                            Text(copiedTag == "ts-diff" ? "Copied ✓" : diff.headline)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(copiedTag == "ts-diff" ? Color(hex: "#34D399") : Color(hex: "#60A5FA"))
                        }
                        .buttonStyle(.plain)
                        .help("Click to copy duration")
                    }
                }

                HStack(spacing: 6) {
                    timestampMiniField(placeholder: "From (timestamp / YYYY-MM-DD)", text: $diffStartInput)
                    Button {
                        let tmp = diffStartInput
                        diffStartInput = diffEndInput
                        diffEndInput = tmp
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(hex: "#9AA0AA"))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .help("Swap From / To")
                    timestampMiniField(placeholder: "To (timestamp / YYYY-MM-DD)", text: $diffEndInput)
                }

                if let diff {
                    HStack(spacing: 12) {
                        Text("Breakdown: \(diff.breakdown)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Color(hex: "#D5D7DB"))
                        Text(String(format: "· %.1f hours", diff.totalHours))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Color(hex: "#8E939C"))
                        Text("· \(diff.totalSeconds)s")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Color(hex: "#8E939C"))
                        Spacer()
                    }
                } else {
                    Text("Fill both From and To (Unix timestamp, date, or click Now) to calculate exact days between them.")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#6B7280"))
                }
            }
            .padding(9)
            .background(Color.white.opacity(0.04))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.08), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private func timestampMiniField(placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 4) {
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Color(hex: "#F5F6F8"))
                .writingToolsBehavior(.disabled)
            Button("Now") {
                text.wrappedValue = String(DevToolsTimestamp.unixSeconds(Date()))
            }
            .buttonStyle(.plain)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(Color(hex: "#60A5FA"))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color(hex: "#60A5FA").opacity(0.14))
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4.5)
        .background(Color.white.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .simultaneousGesture(TapGesture().onEnded { focusPanel() })
    }

    // MARK: - Tab 3: Screen Color Picker (Eyedropper)

    private var colorTab: some View {
        let previewColor = Color(red: currentColor.r, green: currentColor.g, blue: currentColor.b)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    pickColorFromScreen()
                } label: {
                    Label("Pick Color from Screen", systemImage: "eyedropper")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(hex: "#0B0C0E"))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(hex: "#60A5FA"))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)

                HStack(spacing: 5) {
                    Text("HEX")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(hex: "#8E939C"))
                    TextField("#60A5FA", text: $hexInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                        .frame(width: 82)
                        .writingToolsBehavior(.disabled)
                        .onChange(of: hexInput) { _, val in
                            if let parsed = DevToolsColor.parseHex(val) {
                                currentColor = parsed
                            }
                        }
                        .onSubmit {
                            if let parsed = DevToolsColor.parseHex(hexInput) {
                                currentColor = parsed
                                hexInput = parsed.hexString
                                recordColorHistory(parsed.hexString)
                            }
                        }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5.5)
                .background(Color.white.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .simultaneousGesture(TapGesture().onEnded { focusPanel() })

                Spacer()

                Text("Click any format to copy")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color(hex: "#8E939C"))
            }

            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(previewColor)
                    .frame(width: 86, height: 86)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.white.opacity(0.22), lineWidth: 1)
                    )

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    copyValueChip(label: "HEX", value: currentColor.hexString, tag: "col-hex")
                    copyValueChip(label: "RGB", value: currentColor.rgbString, tag: "col-rgb")
                    copyValueChip(label: "HSL", value: currentColor.hslString, tag: "col-hsl")
                    copyValueChip(label: "SwiftUI", value: currentColor.swiftUIString, tag: "col-swiftui")
                }
            }
            .padding(10)
            .background(Color.white.opacity(0.04))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.08), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            if !recentColors.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("RECENT COLORS")
                            .font(.system(size: 9, weight: .semibold))
                            .tracking(0.5)
                            .foregroundStyle(Color(hex: "#8E939C"))
                        Spacer()
                        Button("Clear") {
                            recentColors = []
                            UserDefaults.standard.removeObject(forKey: Self.colorHistoryKey)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color(hex: "#6B7280"))
                    }

                    HStack(spacing: 6) {
                        ForEach(recentColors, id: \.self) { hex in
                            if let c = DevToolsColor.parseHex(hex) {
                                Button {
                                    currentColor = c
                                    hexInput = c.hexString
                                    copyText(c.hexString, tag: "col-hex")
                                } label: {
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(Color(red: c.r, green: c.g, blue: c.b))
                                        .frame(width: 24, height: 24)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6)
                                                .stroke(currentColor.hexString == c.hexString ? Color.white : Color.white.opacity(0.18), lineWidth: currentColor.hexString == c.hexString ? 1.5 : 1)
                                        )
                                }
                                .buttonStyle(.plain)
                                .help("Select & copy \(c.hexString)")
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private func pickColorFromScreen() {
        let sampler = NSColorSampler()
        sampler.show { selected in
            guard let srgb = selected?.usingColorSpace(.sRGB) else { return }
            let picked = DevToolsColor(
                r: Double(srgb.redComponent),
                g: Double(srgb.greenComponent),
                b: Double(srgb.blueComponent)
            )
            Task { @MainActor in
                currentColor = picked
                hexInput = picked.hexString
                recordColorHistory(picked.hexString)
                copyText(picked.hexString, tag: "col-hex")
            }
        }
    }

    private func loadColorHistory() {
        recentColors = UserDefaults.standard.stringArray(forKey: Self.colorHistoryKey) ?? []
    }

    private func recordColorHistory(_ hex: String) {
        var list = recentColors.filter { $0 != hex }
        list.insert(hex, at: 0)
        if list.count > 16 { list = Array(list.prefix(16)) }
        recentColors = list
        UserDefaults.standard.set(list, forKey: Self.colorHistoryKey)
    }

    // MARK: - Shared UI Helpers

    private func actionButton(_ title: String, icon: String, accent: Bool = false, success: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 10, weight: (accent || success) ? .semibold : .medium))
                .foregroundStyle((accent || success) ? Color(hex: "#0B0C0E") : Color(hex: "#F5F6F8"))
                .padding(.horizontal, 8.5)
                .padding(.vertical, 4.5)
                .background(
                    success ? Color(hex: "#34D399") : (accent ? Color(hex: "#60A5FA") : Color.white.opacity(0.09))
                )
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private func copyValueChip(label: String, value: String, tag: String) -> some View {
        let isCopied = copiedTag == tag
        return Button {
            copyText(value, tag: tag)
        } label: {
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color(hex: "#8E939C"))
                Text(isCopied ? "Copied ✓" : value)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(isCopied ? Color(hex: "#34D399") : Color(hex: "#F5F6F8"))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 9.5))
                    .foregroundStyle(isCopied ? Color(hex: "#34D399") : Color(hex: "#6B7280"))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.white.opacity(isCopied ? 0.11 : 0.055))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isCopied ? Color(hex: "#34D399").opacity(0.5) : Color.white.opacity(0.08), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help("Copy \(label): \(value)")
    }
}
#endif
