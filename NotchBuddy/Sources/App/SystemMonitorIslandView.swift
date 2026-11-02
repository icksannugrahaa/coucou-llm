#if !APPSTORE
import SwiftUI
import AppKit

struct SystemMonitorIslandView: View {
    @ObservedObject var state: AppState
    @Environment(\.islandViewActive) private var active
    @ObservedObject private var vitals = MachineVitals.shared
    @State private var order: SystemMonitorProcessOrder = .cpu

    private var processes: [SystemMonitorProcess] {
        SystemMonitorMath.topProcesses(vitals.systemSnapshot?.processes ?? [], sortedBy: order)
    }

    var body: some View {
        ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("hub.page.system-monitor")
                    .font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 8)
                Picker(String(localized: "monitor.processes"), selection: $order) {
                    Text("monitor.cpu").tag(SystemMonitorProcessOrder.cpu)
                    Text("monitor.memory").tag(SystemMonitorProcessOrder.memory)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
            }

            if let snapshot = vitals.systemSnapshot {
                metrics(snapshot)
                HStack(spacing: 18) {
                    Text(verbatim: "↓ " + SystemMonitorFormat.rate(snapshot.networkDownloadBytesPerSecond))
                    Text(verbatim: "↑ " + SystemMonitorFormat.rate(snapshot.networkUploadBytesPerSecond))
                }
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Color(hex: "#F5F6F8"))
                HStack(spacing: 10) {
                    Text("monitor.processes")
                        .font(.system(size: 11, weight: .semibold))
                    Text(verbatim: String(processes.count))
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(Color(hex: "#8E939C"))
                    Spacer()
                }
                HStack(spacing: 8) {
                    Text("monitor.name")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("monitor.cpu")
                        .frame(width: 76, alignment: .trailing)
                    Text("monitor.memory")
                        .frame(width: 100, alignment: .trailing)
                    Color.clear.frame(width: 24, height: 1).accessibilityHidden(true)
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color(hex: "#8E939C"))

                if snapshot.processError != nil {
                    Text("monitor.process-error")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: "#F5F6F8"))
                } else if processes.isEmpty {
                    Text("monitor.empty")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: "#8E939C"))
                } else {
                    VStack(spacing: 0) {
                        ForEach(processes) { process in
                            HStack(spacing: 8) {
                                Text(verbatim: process.name)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(Self.percent(process.cpuPercent))
                                    .frame(width: 76, alignment: .trailing)
                                Text(Self.bytes(process.residentBytes))
                                    .frame(width: 100, alignment: .trailing)
                                Button { confirmForceQuit(process) } label: {
                                    Image(systemName: "xmark.octagon")
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(Color(hex: "#FB923C"))
                                .disabled(!SystemMonitorProcessControl.canForceQuit(process))
                                .help("Force Quit")
                                .accessibilityLabel("Force Quit \(process.name), PID \(process.pid)")
                            }
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .padding(.vertical, 3)
                            .overlay(alignment: .bottom) {
                                if process.id != processes.last?.id {
                                    Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
                                }
                            }
                        }
                    }
                }
            } else {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text("monitor.loading").font(.system(size: 11))
                }
                .foregroundStyle(Color(hex: "#8E939C"))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear(perform: updateVisibility)
        .onChange(of: active) { _, _ in updateVisibility() }
        .onChange(of: state.mode) { _, _ in updateVisibility() }
        .onChange(of: state.focusId) { _, newId in
            if newId != PillCatalog.systemMonitorPillId && state.view == .systemMonitor {
                state.view = .overview
            }
            updateVisibility()
        }
        .onDisappear { vitals.setMonitorVisible(false) }
    }

    private func confirmForceQuit(_ process: SystemMonitorProcess) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Force Quit \(process.name)?"
        alert.informativeText = "PID \(process.pid) will stop immediately. Unsaved changes may be lost."
        alert.addButton(withTitle: "Cancel")
        let confirm = alert.addButton(withTitle: "Force Quit")
        confirm.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        if let error = SystemMonitorProcessControl.forceQuit(process) {
            let failure = NSAlert()
            failure.alertStyle = .warning
            failure.messageText = "Unable to Force Quit"
            failure.informativeText = error
            failure.addButton(withTitle: "OK")
            failure.runModal()
        }
    }

    private func updateVisibility() {
        vitals.setMonitorVisible(active && state.mode == .expanded
            && state.focusId == PillCatalog.systemMonitorPillId)
    }

    private func metrics(_ snapshot: SystemMonitorSnapshot) -> some View {
        HStack(spacing: 0) {
            metric(String(localized: "monitor.cpu"),
                   snapshot.cpuPercent.map { Self.percent($0) } ?? String(localized: "monitor.sampling"),
                   "\(snapshot.cpuName) · \(snapshot.coreCount) \(String(localized: "monitor.cores"))")
            separator
            metric(String(localized: "monitor.memory"), Self.bytes(snapshot.memoryUsed),
                   "\(String(localized: "monitor.total")): \(Self.bytes(snapshot.memoryTotal))")
                .help(String(localized: "monitor.memory-note"))
            separator
            metric(String(localized: "monitor.storage"), SystemMonitorFormat.storageBytes(Self.storageUsed(snapshot)),
                   "\(String(localized: "monitor.available")): \(SystemMonitorFormat.storageBytes(snapshot.storageAvailable)) / \(SystemMonitorFormat.storageBytes(snapshot.storageTotal))")
            separator
            metric(String(localized: "monitor.battery"),
                   snapshot.battery.map { "\($0.percent)%" } ?? String(localized: "monitor.unavailable"),
                   Self.powerNote(snapshot.battery),
                   symbol: snapshot.battery?.onPower == true ? "bolt.fill" : nil)
        }
        .frame(height: 52)
    }

    private var separator: some View {
        Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1, height: 38)
    }

    private func metric(_ title: String, _ value: String, _ note: String, symbol: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title)
                .font(.system(size: 10))
                .foregroundStyle(Color(hex: "#8E939C"))
            HStack(spacing: 4) {
                Text(verbatim: value)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color(hex: "#FB923C"))
                        .accessibilityHidden(true)
                }
            }
            Text(verbatim: note)
                .font(.system(size: 9))
                .foregroundStyle(Color(hex: "#8E939C"))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
    }

    private static func storageUsed(_ snapshot: SystemMonitorSnapshot) -> UInt64? {
        guard let total = snapshot.storageTotal, let available = snapshot.storageAvailable, available <= total else { return nil }
        return total - available
    }

    private static func bytes(_ value: UInt64?) -> String {
        guard let value, let signed = Int64(exactly: value) else { return String(localized: "monitor.unavailable") }
        return ByteCountFormatter.string(fromByteCount: signed, countStyle: .memory)
    }

    private static func percent(_ value: Double?) -> String {
        guard let value else { return String(localized: "monitor.sampling") }
        return value.formatted(.number.precision(.fractionLength(1))) + "%"
    }

    private static func powerNote(_ battery: SystemMonitorBattery?) -> String {
        guard let battery else { return String(localized: "monitor.unavailable") }
        return String(localized: battery.onPower ? "monitor.on-power" : "monitor.on-battery")
    }
}

enum SystemMonitorFormat {
    static func storageBytes(_ value: UInt64?) -> String {
        guard let value else { return String(localized: "monitor.unavailable") }
        return (Double(value) / 1_000_000_000).formatted(.number.precision(.fractionLength(0))) + " GB"
    }

    static func memory(_ snapshot: SystemMonitorSnapshot?) -> String {
        guard let snapshot, let used = snapshot.memoryUsed, snapshot.memoryTotal > 0 else { return "—" }
        let usedGB = (Double(used) / 1_073_741_824).formatted(.number.precision(.fractionLength(1)))
        let totalGB = (Double(snapshot.memoryTotal) / 1_073_741_824).formatted(.number.precision(.fractionLength(0)))
        return usedGB + "G/" + totalGB + "G"
    }

    static func storage(_ snapshot: SystemMonitorSnapshot?) -> String {
        guard let snapshot, let total = snapshot.storageTotal, let available = snapshot.storageAvailable,
              total > 0, available <= total else { return "—" }
        let usedGB = (Double(total - available) / 1_000_000_000).formatted(.number.precision(.fractionLength(0)))
        let totalGB = (Double(total) / 1_000_000_000).formatted(.number.precision(.fractionLength(0)))
        return usedGB + "GB/" + totalGB + "GB"
    }

    static func rate(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return "—" }
        let units = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]
        var amount = value
        var index = 0
        while amount >= 1000 && index < units.count - 1 {
            amount /= 1000
            index += 1
        }
        return amount.formatted(.number.precision(.fractionLength(amount < 10 && index > 0 ? 1 : 0))) + " " + units[index]
    }
}

struct SystemMonitorCompactView: View {
    @ObservedObject private var vitals = MachineVitals.shared

    var body: some View {
        let snapshot = vitals.systemSnapshot
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                row("CPU", snapshot?.cpuPercent.map { $0.formatted(.number.precision(.fractionLength(0))) + "%" } ?? "—")
                row("RAM", SystemMonitorFormat.memory(snapshot))
                row("SSD", SystemMonitorFormat.storage(snapshot))
            }
            .frame(width: 96)
            .padding(.leading, 64)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 1) {
                row("↓", SystemMonitorFormat.rate(snapshot?.networkDownloadBytesPerSecond))
                row("↑", SystemMonitorFormat.rate(snapshot?.networkUploadBytesPerSecond))
            }
            .frame(width: 72)
        }
        .padding(.horizontal, 4)
        .font(.system(size: 9, weight: .medium))
        .monospacedDigit()
        .allowsHitTesting(false)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(spacing: 3) {
            Text(verbatim: label).foregroundStyle(Color(hex: "#8E939C"))
            Text(verbatim: value).foregroundStyle(Color(hex: "#F5F6F8"))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct SystemMonitorPillSummaryView: View {
    @ObservedObject private var vitals = MachineVitals.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("hub.page.system-monitor")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(hex: "#F5F6F8"))
                .lineLimit(1)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                GridRow {
                    summary(String(localized: "monitor.memory"), SystemMonitorFormat.memory(vitals.systemSnapshot))
                    summary(String(localized: "monitor.cpu"),
                            vitals.systemSnapshot?.cpuPercent.map { Self.percent($0) } ?? "—")
                }
                GridRow {
                    summary(String(localized: "monitor.storage"), SystemMonitorFormat.storage(vitals.systemSnapshot))
                    summary(String(localized: "monitor.battery"),
                            vitals.systemSnapshot?.battery.map { "\($0.percent)%" } ?? "—")
                }
            }
        }
        .padding(.top, 6)
        .padding(.leading, 108)
        .padding(.trailing, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func summary(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(.system(size: 9))
                .foregroundStyle(Color(hex: "#8E939C"))
                .lineLimit(1)
            Text(verbatim: value)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(hex: "#F5F6F8"))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func bytes(_ value: UInt64?) -> String {
        guard let value, let signed = Int64(exactly: value) else { return String(localized: "monitor.sampling") }
        return ByteCountFormatter.string(fromByteCount: signed, countStyle: .memory)
    }

    private static func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + "%"
    }
}
#endif
