#if !APPSTORE
import Foundation
import Darwin

struct SystemMonitorSnapshot: Sendable {
    let cpuName: String
    let coreCount: Int
    let cpuPercent: Double?
    let memoryTotal: UInt64
    let memoryUsed: UInt64?
    let battery: SystemMonitorBattery?
    var networkDownloadBytesPerSecond: Double? = nil
    var networkUploadBytesPerSecond: Double? = nil
    let storageTotal: UInt64?
    let storageAvailable: UInt64?
    let storageName: String
    let processes: [SystemMonitorProcess]
    let processError: String?
    let sampledAt: Date
}

struct SystemMonitorBattery: Sendable {
    let percent: Int
    let onPower: Bool
}

struct SystemMonitorProcess: Identifiable, Sendable {
    let pid: Int32
    let name: String
    let cpuPercent: Double?
    let residentBytes: UInt64?
    var startTime: UInt64? = nil
    var id: Int32 { pid }
}

enum SystemMonitorProcessControl {
    static func canForceQuit(_ process: SystemMonitorProcess) -> Bool {
        process.pid > 1 && process.pid != getpid() && process.startTime != nil
    }

    static func forceQuit(_ process: SystemMonitorProcess) -> String? {
        guard canForceQuit(process) else { return "This process cannot be force quit." }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(process.pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid() else {
            return "Process unavailable or owned by another user. Refresh and try again."
        }
        var usage = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(process.pid, RUSAGE_INFO_V2, $0)
            }
        }
        guard result == 0, usage.ri_proc_start_abstime == process.startTime else {
            return "Process changed or already exited. Refresh and try again."
        }
        guard kill(process.pid, SIGKILL) == 0 else {
            let code = errno
            return "Force Quit failed: \(String(cString: strerror(code))) (\(code))."
        }
        return nil
    }
}

enum SystemMonitorProcessOrder: Equatable {
    case cpu
    case memory
}

enum SystemMonitorMath {
    struct Ticks: Sendable {
        let busy: UInt64
        let total: UInt64
    }

    struct ProcessBaseline: Sendable {
        let start: UInt64
        let cpuNanoseconds: Double
        let sampledNanoseconds: UInt64
    }

    struct NetworkCounters: Sendable {
        let index: UInt32
        let received: UInt64
        let sent: UInt64
    }

    struct NetworkBaseline: Sendable {
        let interfaces: [String: NetworkCounters]
        let sampledNanoseconds: UInt64
    }

    struct NetworkRate: Sendable {
        let download: Double
        let upload: Double
    }

    static func networkRate(current: NetworkBaseline, previous: NetworkBaseline?) -> NetworkRate? {
        guard let previous, current.sampledNanoseconds > previous.sampledNanoseconds else { return nil }
        let seconds = Double(current.sampledNanoseconds - previous.sampledNanoseconds) / 1_000_000_000
        var download = 0.0
        var upload = 0.0
        for (name, counters) in current.interfaces {
            guard let old = previous.interfaces[name], counters.index == old.index,
                  counters.received >= old.received, counters.sent >= old.sent else { continue }
            // Subtract before converting; never interpret a 32-bit wrap/reset as traffic.
            download += Double(counters.received - old.received) / seconds
            upload += Double(counters.sent - old.sent) / seconds
        }
        return NetworkRate(download: download, upload: upload)
    }

    struct NetworkState: Sendable {
        private(set) var baseline: NetworkBaseline?

        mutating func update(_ current: NetworkBaseline?) -> NetworkRate? {
            defer { baseline = current }
            guard let current else { return nil }
            return SystemMonitorMath.networkRate(current: current, previous: baseline)
        }
    }

    static func shouldRun(moodEnabled: Bool, onScreen: Bool, monitorVisible: Bool) -> Bool {
        (moodEnabled && onScreen) || monitorVisible
    }

    static func shouldScan(monitorVisible: Bool, moodDemand: Bool, busy: Bool) -> Bool {
        monitorVisible || (moodDemand && busy)
    }

    static func topProcesses(_ processes: [SystemMonitorProcess], sortedBy order: SystemMonitorProcessOrder,
                             limit: Int = 5) -> [SystemMonitorProcess] {
        guard limit > 0 else { return [] }
        return processes.sorted { lhs, rhs in
            switch order {
            case .cpu:
                let left = lhs.cpuPercent ?? -1
                let right = rhs.cpuPercent ?? -1
                if left != right { return left > right }
            case .memory:
                let left = lhs.residentBytes ?? 0
                let right = rhs.residentBytes ?? 0
                if left != right { return left > right }
            }
            return lhs.pid < rhs.pid
        }.prefix(limit).map { $0 }
    }

    static func cpuPercent(current: Ticks, previous: Ticks?) -> Double? {
        guard let previous, current.total > previous.total, current.busy >= previous.busy else { return nil }
        return min(100, max(0, Double(current.busy - previous.busy) / Double(current.total - previous.total) * 100))
    }

    static func processPercent(current: ProcessBaseline, previous: ProcessBaseline?) -> Double? {
        guard let previous, current.start == previous.start,
              current.sampledNanoseconds > previous.sampledNanoseconds,
              current.cpuNanoseconds >= previous.cpuNanoseconds else { return nil }
        return (current.cpuNanoseconds - previous.cpuNanoseconds)
            / Double(current.sampledNanoseconds - previous.sampledNanoseconds) * 100
    }

    static func memoryUsed(active: UInt64, wired: UInt64, compressed: UInt64, pageSize: UInt64) -> UInt64? {
        let (first, overflow1) = active.addingReportingOverflow(wired)
        let (pages, overflow2) = first.addingReportingOverflow(compressed)
        let (bytes, overflow3) = pages.multipliedReportingOverflow(by: pageSize)
        return overflow1 || overflow2 || overflow3 ? nil : bytes
    }
}

/// One serialized worker; callers own scheduling and supply the shared host CPU reading.
actor SystemMonitorSampler {
    private var generation: UInt64?
    private var processTimes: [Int32: SystemMonitorMath.ProcessBaseline] = [:]
    private var network = SystemMonitorMath.NetworkState()
    private let cpuName = SystemMonitorReaders.cpuName()

    func sample(cpuPercent: Double?, generation: UInt64, battery: SystemMonitorBattery?,
                includeDetails: Bool, includeProcesses: Bool) -> SystemMonitorSnapshot {
        if self.generation != generation {
            processTimes.removeAll()
            network = SystemMonitorMath.NetworkState()
            self.generation = generation
        }
        let scan: SystemMonitorReaders.Scan
        if includeProcesses {
            scan = SystemMonitorReaders.processes(previous: processTimes)
            processTimes = scan.baselines
        } else {
            scan = SystemMonitorReaders.Scan(processes: [], baselines: processTimes, error: nil)
        }
        let storage = includeDetails ? SystemMonitorReaders.storage() : nil
        let rate = network.update(SystemMonitorReaders.networkCounters())
        return SystemMonitorSnapshot(
            cpuName: cpuName, coreCount: ProcessInfo.processInfo.activeProcessorCount,
            cpuPercent: cpuPercent, memoryTotal: ProcessInfo.processInfo.physicalMemory,
            memoryUsed: SystemMonitorReaders.memoryUsed(), battery: battery,
            networkDownloadBytesPerSecond: rate?.download, networkUploadBytesPerSecond: rate?.upload,
            storageTotal: storage?.total, storageAvailable: storage?.available,
            storageName: storage?.name ?? "Home volume", processes: scan.processes,
            processError: scan.error, sampledAt: Date())
    }
}

enum SystemMonitorReaders {
    static func isPhysicalNetworkInterface(name: String, flags: UInt32, type: UInt8) -> Bool {
        let suffix = name.dropFirst(2)
        return flags & UInt32(IFF_UP) != 0 && flags & UInt32(IFF_LOOPBACK) == 0
            && type == UInt8(IFT_ETHER) && name.hasPrefix("en")
            && !suffix.isEmpty && suffix.allSatisfy { $0.isASCII && $0.isNumber }
    }

    static func networkCounters() -> SystemMonitorMath.NetworkBaseline? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return nil }
        defer { freeifaddrs(head) }
        var interfaces: [String: SystemMonitorMath.NetworkCounters] = [:]
        var cursor = head
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let interface = entry.pointee
            guard let address = interface.ifa_addr, Int32(address.pointee.sa_family) == AF_LINK,
                  let data = interface.ifa_data, let rawName = interface.ifa_name else { continue }
            let name = String(cString: rawName)
            let counters = data.assumingMemoryBound(to: if_data.self).pointee
            guard isPhysicalNetworkInterface(name: name, flags: interface.ifa_flags,
                                             type: counters.ifi_type) else { continue }
            let link = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_dl.self).pointee
            // getifaddrs exposes if_data's 32-bit counters, not if_data64.
            interfaces[name] = .init(index: UInt32(link.sdl_index), received: UInt64(counters.ifi_ibytes),
                                     sent: UInt64(counters.ifi_obytes))
        }
        return .init(interfaces: interfaces, sampledNanoseconds: DispatchTime.now().uptimeNanoseconds)
    }

    static func cpuTicks() -> SystemMonitorMath.Ticks? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let busy = UInt64(info.cpu_ticks.0) + UInt64(info.cpu_ticks.1) + UInt64(info.cpu_ticks.3)
        return .init(busy: busy, total: busy + UInt64(info.cpu_ticks.2))
    }

    static func cpuName() -> String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return "CPU" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else { return "CPU" }
        return decode(buffer)
    }

    static func memoryUsed() -> UInt64? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var pageSize: vm_size_t = 0
        guard host_page_size(host, &pageSize) == KERN_SUCCESS else { return nil }
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return SystemMonitorMath.memoryUsed(active: UInt64(info.active_count), wired: UInt64(info.wire_count),
                                            compressed: UInt64(info.compressor_page_count), pageSize: UInt64(pageSize))
    }

    struct Storage: Sendable {
        let total: UInt64?
        let available: UInt64?
        let name: String
    }

    static func storage() -> Storage? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let values = try? home.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeNameKey]) else { return nil }
        return Storage(total: values.volumeTotalCapacity.flatMap { UInt64(exactly: $0) },
                       available: values.volumeAvailableCapacity.flatMap { UInt64(exactly: $0) },
                       name: values.volumeName ?? "Home volume")
    }

    struct Scan: Sendable {
        let processes: [SystemMonitorProcess]
        let baselines: [Int32: SystemMonitorMath.ProcessBaseline]
        let error: String?
    }

    static func processes(previous: [Int32: SystemMonitorMath.ProcessBaseline]) -> Scan {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return Scan(processes: [], baselines: [:], error: processError()) }
        var capacity = Int(estimate) + 64
        var pids: [Int32]
        var found: Int32
        // Retry a full buffer: processes can spawn between the size query and enumeration.
        repeat {
            pids = [Int32](repeating: 0, count: capacity)
            found = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
            guard found > 0 else { return Scan(processes: [], baselines: [:], error: processError()) }
            if Int(found) < capacity { break }
            capacity *= 2
            if capacity > 1_048_576 {
                return Scan(processes: [], baselines: [:], error: "Process list kept growing; retry next sample.")
            }
        } while true

        var timebase = mach_timebase_info_data_t()
        let hasTimebase = mach_timebase_info(&timebase) == KERN_SUCCESS && timebase.denom != 0
        let factor = hasTimebase ? Double(timebase.numer) / Double(timebase.denom) : nil
        var baselines: [Int32: SystemMonitorMath.ProcessBaseline] = [:]
        var result: [SystemMonitorProcess] = []
        for pid in Set(pids.prefix(Int(found))) where pid > 0 {
            var buffer = [CChar](repeating: 0, count: 1024)
            let named = proc_name(pid, &buffer, UInt32(buffer.count)) > 0
            let name = named ? decode(buffer) : ""
            var usage = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            } == 0
            var percent: Double?
            if ok, let factor {
                // XNU task_power_info_locked exports Mach absolute ticks, not nanoseconds.
                let baseline = SystemMonitorMath.ProcessBaseline(start: usage.ri_proc_start_abstime,
                    cpuNanoseconds: (Double(usage.ri_user_time) + Double(usage.ri_system_time)) * factor,
                    sampledNanoseconds: DispatchTime.now().uptimeNanoseconds)
                percent = SystemMonitorMath.processPercent(current: baseline, previous: previous[pid])
                baselines[pid] = baseline
            }
            result.append(SystemMonitorProcess(pid: pid, name: name.isEmpty ? "PID \(pid)" : name,
                                               cpuPercent: percent, residentBytes: ok ? usage.ri_resident_size : nil,
                                               startTime: ok ? usage.ri_proc_start_abstime : nil))
        }
        result.sort {
            if ($0.cpuPercent ?? -1) != ($1.cpuPercent ?? -1) { return ($0.cpuPercent ?? -1) > ($1.cpuPercent ?? -1) }
            return $0.pid < $1.pid
        }
        return Scan(processes: result, baselines: baselines, error: nil)
    }

    private static func processError() -> String {
        let code = errno
        return "Cannot enumerate processes: \(String(cString: strerror(code))) (\(code))."
    }

    private static func decode(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
#endif
