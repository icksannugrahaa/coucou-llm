#if !APPSTORE
import SwiftUI
import AppKit

struct ClipsIslandView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case recent
        case kept

        var id: String { rawValue }
        var label: String {
            switch self {
            case .recent: "Recent"
            case .kept: "Kept"
            }
        }
    }

    @ObservedObject var state: AppState
    @ObservedObject private var keeper = ClipKeeper.shared
    @ObservedObject private var phone = PhoneBridgeStore.shared
    @State private var activeTab: Tab = .recent
    @State private var query = ""
    @State private var copiedId: UUID? = nil
    @State private var keptFeedback = false

    private var items: [ClipKeeper.Clip] {
        let base = activeTab == .recent ? keeper.recent : keeper.kept
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.text.lowercased().contains(q)
                || ($0.app?.lowercased().contains(q) ?? false)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text("Copies")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(hex: "#F5F6F8"))

                Picker("Clips", selection: $activeTab) {
                    Text("Recent (\(keeper.recent.count))").tag(Tab.recent)
                    Text("Kept (\(keeper.kept.count))").tag(Tab.kept)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 175)

                Spacer(minLength: 4)

                if phone.canSyncClipboard {
                    Button {
                        keeper.syncSnapshotToPhone()
                    } label: {
                        Label(phone.primaryDeviceName, systemImage: "iphone")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Color(hex: "#34D399"))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color(hex: "#34D399").opacity(0.14))
                            .clipShape(Capsule())
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help("Synced over LAN with \(phone.primaryDeviceName) — click to sync existing copies now")
                }

                recentRetentionMenu

                Button {
                    if keeper.keepClipboard() {
                        keptFeedback = true
                        activeTab = .kept
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { keptFeedback = false }
                    }
                } label: {
                    Label(keptFeedback ? "Kept ✓" : "Keep Clipboard", systemImage: keptFeedback ? "checkmark" : "pin")
                        .font(.system(size: 10, weight: .medium))
                }
                .help("Save whatever text is currently on your clipboard permanently")

                Toggle("Watch", isOn: $keeper.watching)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10))
                    .help("Automatically record copied text (passwords excluded)")
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: "#8E939C"))
                TextField("Filter copied text or app…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .writingToolsBehavior(.disabled)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: "#8E939C"))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .simultaneousGesture(TapGesture().onEnded {
                NSApp.windows.first(where: { $0 is IslandPanel })?.makeKey()
            })

            if items.isEmpty {
                VStack(spacing: 4) {
                    Text(emptyMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: "#8E939C"))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 4) {
                        ForEach(items) { clip in
                            clipRow(clip)
                        }
                    }
                }
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { keeper.pruneRecent() }
    }

    private var recentRetentionMenu: some View {
        Menu {
            ForEach(ClipKeeper.RecentRetention.allCases) { option in
                Button {
                    keeper.recentRetention = option
                } label: {
                    if option == keeper.recentRetention {
                        Label(option.menuLabel, systemImage: "checkmark")
                    } else {
                        Text(option.menuLabel)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 9.5))
                Text("Save: \(keeper.recentRetention.shortLabel)")
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8))
            }
            .foregroundStyle(Color(hex: "#C9CDD4"))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Recent Save: \(keeper.recentRetention.menuLabel)")
    }

    private var emptyMessage: String {
        if !query.isEmpty { return "No copied items match “\(query)”." }
        if activeTab == .recent {
            guard keeper.watching else {
                return "Clipboard watching is off. Turn on Watch or click Keep Clipboard."
            }
            if keeper.recentRetention == .last {
                return "Nothing copied yet. Recent Save is set to Last (keeps only the latest copied item)."
            }
            return "No copies in the last \(keeper.recentRetention.menuLabel). Copy any text (⌘C) and it will appear here. Passwords are excluded."
        }
        return "No kept copies yet. Click the pin icon on any recent copy to save it permanently."
    }

    private func clipRow(_ clip: ClipKeeper.Clip) -> some View {
        let isCopied = copiedId == clip.id
        return HStack(spacing: 8) {
            Button {
                copy(clip)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(clip.text.replacingOccurrences(of: "\n", with: " ↵ "))
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        if let app = clip.app, !app.isEmpty {
                            Text(app)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(Color(hex: "#60A5FA"))
                        }
                        Text(clip.date, style: .relative)
                            .font(.system(size: 9))
                            .foregroundStyle(Color(hex: "#8E939C"))
                        Text("· \(clip.text.count) chars")
                            .font(.system(size: 9))
                            .foregroundStyle(Color(hex: "#6B7280"))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 4) {
                Button {
                    copy(clip)
                } label: {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isCopied ? Color(hex: "#34D399") : Color(hex: "#AEB4BE"))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help("Copy to clipboard")

                if activeTab == .recent {
                    Button {
                        keeper.keep(clip)
                    } label: {
                        Image(systemName: "pin")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color(hex: "#FBBF24"))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .help("Keep permanently on disk")
                }

                Button {
                    keeper.remove(clip)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(hex: "#8E939C"))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help("Remove")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.white.opacity(isCopied ? 0.11 : 0.04))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(isCopied ? Color(hex: "#34D399").opacity(0.45) : Color.white.opacity(0.06), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private func copy(_ clip: ClipKeeper.Clip) {
        keeper.copy(clip.text)
        copiedId = clip.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if copiedId == clip.id { copiedId = nil }
        }
    }
}
#endif
