import Foundation
import Darwin

@main
struct SystemMonitorTests {
    static func testNetwork() {
        typealias Math = SystemMonitorMath
        func counters(_ received: UInt64, _ sent: UInt64, index: UInt32 = 1) -> Math.NetworkCounters {
            .init(index: index, received: received, sent: sent)
        }
        func sample(_ time: UInt64, _ interfaces: [String: Math.NetworkCounters]) -> Math.NetworkBaseline {
            .init(interfaces: interfaces, sampledNanoseconds: time)
        }
        let old = sample(1_000_000_000, ["en0": counters(100, 200), "en1": counters(50, 60)])
        let next = sample(3_000_000_000, ["en0": counters(300, 600), "en1": counters(150, 260)])
        precondition(Math.networkRate(current: old, previous: nil) == nil)
        let rate = Math.networkRate(current: next, previous: old)!
        precondition(rate.download == 150 && rate.upload == 300)
        precondition(Math.networkRate(current: old, previous: old) == nil)
        precondition(Math.networkRate(current: old, previous: next) == nil)
        let changed = sample(3_000_000_000, ["en0": counters(300, 600), "en2": counters(.max, .max)])
        let changedRate = Math.networkRate(current: changed, previous: old)!
        precondition(changedRate.download == 100 && changedRate.upload == 200)
        for reset in [counters(1, 600), counters(300, 1), counters(300, 600, index: 9)] {
            let current = sample(3_000_000_000, ["en0": reset, "en1": counters(150, 260)])
            let result = Math.networkRate(current: current, previous: old)!
            precondition(result.download == 50 && result.upload == 100)
        }
        let wrap = sample(1, ["en0": counters(UInt64(UInt32.max), UInt64(UInt32.max))])
        let wrapped = sample(1_000_000_001, ["en0": counters(5, 6)])
        precondition(Math.networkRate(current: wrapped, previous: wrap)!.download == 0)
        let large = sample(1, ["en0": counters(UInt64.max - 100, UInt64.max - 200)])
        let largeNext = sample(1_000_000_001, ["en0": counters(UInt64.max, UInt64.max)])
        let largeRate = Math.networkRate(current: largeNext, previous: large)!
        precondition(largeRate.download == 100 && largeRate.upload == 200)
        var state = Math.NetworkState()
        precondition(state.update(old) == nil)
        precondition(state.update(next)?.download == 150)
        precondition(state.update(nil) == nil && state.baseline == nil)
        precondition(state.update(next) == nil)
        precondition(state.update(sample(4_000_000_000, [:]))?.download == 0)
        precondition(state.update(sample(5_000_000_000, ["en0": counters(.max, .max)]))?.download == 0)
        precondition(state.update(sample(6_000_000_000, ["en0": counters(.max, .max)]))?.download == 0)
        state = Math.NetworkState()
        precondition(state.update(old) == nil)
        precondition(state.update(wrapped)?.download == 0)
        precondition(state.update(sample(2_000_000_001, ["en0": counters(15, 26)]))?.download == 10)
        let up = UInt32(IFF_UP)
        precondition(SystemMonitorReaders.isPhysicalNetworkInterface(name: "en0", flags: up, type: UInt8(IFT_ETHER)))
        precondition(!SystemMonitorReaders.isPhysicalNetworkInterface(name: "en0", flags: 0, type: UInt8(IFT_ETHER)))
        precondition(!SystemMonitorReaders.isPhysicalNetworkInterface(name: "en0", flags: up | UInt32(IFF_LOOPBACK), type: UInt8(IFT_ETHER)))
        precondition(!SystemMonitorReaders.isPhysicalNetworkInterface(name: "en0", flags: up, type: 0))
        for name in ["lo0", "utun0", "bridge0", "awdl0", "llw0", "tap0", "vmenet0", "en", "en0x"] {
            precondition(!SystemMonitorReaders.isPhysicalNetworkInterface(name: name, flags: up, type: UInt8(IFT_ETHER)))
        }
    }

    static func testForceQuit() async throws {
        for pid: Int32 in [-1, 0, 1, getpid()] {
            let protected = SystemMonitorProcess(pid: pid, name: "protected", cpuPercent: nil,
                                                 residentBytes: nil, startTime: 1)
            precondition(!SystemMonitorProcessControl.canForceQuit(protected))
            precondition(SystemMonitorProcessControl.forceQuit(protected) != nil)
        }
        let child = Process()
        let input = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/cat")
        child.standardInput = input
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            if child.isRunning { child.terminate(); child.waitUntilExit() }
        }
        let sample = await SystemMonitorSampler().sample(cpuPercent: nil, generation: 1, battery: nil,
                                                        includeDetails: true, includeProcesses: true)
        let target = sample.processes.first { $0.pid == child.processIdentifier }!
        precondition(target.startTime != nil)
        var stale = target
        stale.startTime = target.startTime! &+ 1
        precondition(SystemMonitorProcessControl.forceQuit(stale) != nil)
        precondition(child.isRunning)
        stale.startTime = nil
        precondition(!SystemMonitorProcessControl.canForceQuit(stale))
        precondition(SystemMonitorProcessControl.forceQuit(target) == nil)
        child.waitUntilExit()
        precondition(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL)
        precondition(SystemMonitorProcessControl.forceQuit(target) != nil)
        print("PASS: Force Quit protected PIDs, missing/stale identity, controlled child SIGKILL, exited target")
    }

    static func main() async throws {
        typealias Math = SystemMonitorMath
        testNetwork()
        try await testForceQuit()
        precondition(SystemMonitorReaders.networkCounters() != nil, "getifaddrs failed")
        for enabled in [false, true] {
            for screen in [false, true] {
                for monitor in [false, true] {
                    precondition(Math.shouldRun(moodEnabled: enabled, onScreen: screen, monitorVisible: monitor) == ((enabled && screen) || monitor))
                    precondition(Math.shouldScan(monitorVisible: monitor, moodDemand: enabled && screen, busy: true) == (monitor || (enabled && screen)))
                    precondition(Math.shouldScan(monitorVisible: monitor, moodDemand: enabled && screen, busy: false) == monitor)
                }
            }
        }
        precondition(Math.cpuPercent(current: .init(busy: 1, total: 2), previous: nil) == nil)
        precondition(Math.cpuPercent(current: .init(busy: 50, total: 100), previous: .init(busy: 10, total: 20)) == 50)
        precondition(Math.cpuPercent(current: .init(busy: 0, total: 100), previous: .init(busy: 10, total: 20)) == nil)
        precondition(Math.memoryUsed(active: 2, wired: 3, compressed: 4, pageSize: 4096) == 36864)
        precondition(Math.memoryUsed(active: .max, wired: 1, compressed: 0, pageSize: 4096) == nil)
        let old = Math.ProcessBaseline(start: 1, cpuNanoseconds: 100, sampledNanoseconds: 100)
        precondition(Math.processPercent(current: .init(start: 1, cpuNanoseconds: 300, sampledNanoseconds: 200), previous: old) == 200)
        precondition(Math.processPercent(current: .init(start: 2, cpuNanoseconds: 300, sampledNanoseconds: 200), previous: old) == nil)
        precondition(Math.processPercent(current: .init(start: 1, cpuNanoseconds: 50, sampledNanoseconds: 200), previous: old) == nil)
        let processes = (1...7).map { index in
            SystemMonitorProcess(pid: Int32(index), name: "process-\(index)",
                                 cpuPercent: Double(index), residentBytes: UInt64(8 - index) * 1024)
        }
        precondition(Math.topProcesses(processes, sortedBy: .cpu).map(\.pid) == [7, 6, 5, 4, 3])
        precondition(Math.topProcesses(processes, sortedBy: .memory).map(\.pid) == [1, 2, 3, 4, 5])
        precondition(Math.topProcesses(processes, sortedBy: .cpu, limit: 0).isEmpty)
        let sampler = SystemMonitorSampler()
        let first = await sampler.sample(
            cpuPercent: nil,
            generation: 1,
            battery: .init(percent: 82, onPower: true),
            includeDetails: true,
            includeProcesses: true)
        precondition(first.processError == nil && !first.processes.isEmpty)
        precondition(first.processes.allSatisfy { $0.cpuPercent == nil })
        precondition(first.networkDownloadBytesPerSecond == nil && first.networkUploadBytesPerSecond == nil)
        precondition(first.memoryTotal > 0 && (first.memoryUsed ?? 0) > 0)
        precondition(first.battery?.percent == 82 && first.battery?.onPower == true)
        precondition((first.storageTotal ?? 0) >= (first.storageAvailable ?? 0))
        precondition(first.processes.contains { $0.pid == getpid() && $0.residentBytes != nil })
        let hostBefore = SystemMonitorReaders.cpuTicks()!
        // Burn one core briefly: validates Darwin rusage units against monotonic wall time.
        let started = DispatchTime.now().uptimeNanoseconds
        var value = 1.0
        while DispatchTime.now().uptimeNanoseconds - started < 500_000_000 {
            value = sin(value) + 1.01
        }
        let second = await sampler.sample(cpuPercent: 1, generation: 1, battery: nil,
                          includeDetails: true, includeProcesses: true)
        precondition(second.networkDownloadBytesPerSecond.map { $0.isFinite && $0 >= 0 } == true)
        precondition(second.networkUploadBytesPerSecond.map { $0.isFinite && $0 >= 0 } == true)
        let own = second.processes.first { $0.pid == getpid() }!
        precondition((own.cpuPercent ?? 0) > 10 && (own.cpuPercent ?? 1000) < 200, "CPU units invalid: \(String(describing: own.cpuPercent))")
        precondition(Math.cpuPercent(current: SystemMonitorReaders.cpuTicks()!, previous: hostBefore) != nil)
        let idle = await sampler.sample(cpuPercent: nil, generation: 2, battery: nil,
                        includeDetails: false, includeProcesses: false)
        precondition(idle.processes.isEmpty && idle.processError == nil)
        precondition(idle.memoryUsed != nil && idle.storageTotal == nil)
        precondition(idle.networkDownloadBytesPerSecond == nil && idle.networkUploadBytesPerSecond == nil)
        let idleNext = await sampler.sample(cpuPercent: nil, generation: 2, battery: nil,
                            includeDetails: false, includeProcesses: false)
        precondition(idleNext.processes.isEmpty && idleNext.storageTotal == nil)
        precondition(idleNext.networkDownloadBytesPerSecond != nil && idleNext.networkUploadBytesPerSecond != nil)
        let reset = await sampler.sample(cpuPercent: nil, generation: 3, battery: nil,
                         includeDetails: false, includeProcesses: true)
        precondition(reset.processes.allSatisfy { $0.cpuPercent == nil })
        precondition(reset.memoryUsed != nil && reset.storageTotal == nil)
        precondition(reset.networkDownloadBytesPerSecond == nil && reset.networkUploadBytesPerSecond == nil)
        print("PASS: network math/interface changes/reset/failure/filter/live reader, demand gating, deltas, overflow, PID reuse, live RAM/storage/process enumeration, reset")
        print("Live: \(first.cpuName), \(first.processes.count) processes, own CPU \(own.cpuPercent!)%, RAM \(first.memoryUsed!) bytes, checksum \(value)")
    }
}
