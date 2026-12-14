import Darwin
import Foundation
import PocketknifeKit

/// Low-level readers for CPU, memory, storage and processes (all public APIs).
enum SystemStats {
    struct CPUTicks {
        let user: UInt64
        let system: UInt64
        let idle: UInt64
        let nice: UInt64
    }

    struct CPUUsage {
        /// 0...1
        let user: Double
        let system: Double
        var total: Double { min(1, user + system) }
    }

    enum MemoryPressure {
        case normal, warning, critical

        var title: String {
            switch self {
            case .normal: "Normal"
            case .warning: "Elevated"
            case .critical: "Critical"
            }
        }
    }

    struct Memory {
        /// Like Activity Monitor's "Memory Used": app memory + wired + compressed.
        let used: UInt64
        let total: UInt64
        let swapUsed: UInt64
        let pressure: MemoryPressure
        /// Held by the memory compressor.
        var compressed: UInt64 = 0
        /// File-backed and purgeable pages macOS can drop at any time.
        var cached: UInt64 = 0
        var fraction: Double { total > 0 ? min(1, Double(used) / Double(total)) : 0 }
    }

    struct Storage {
        let total: Int64
        let available: Int64
        var used: Int64 { max(0, total - available) }
        var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    }

    struct TopProcess: Identifiable {
        let id = UUID()
        let name: String
        /// Percent of one core, like Activity Monitor (can exceed 100).
        let cpuPercent: Double
        /// Resident memory.
        var memoryBytes: UInt64 = 0
    }

    // MARK: CPU

    static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        // Order: CPU_STATE_USER, CPU_STATE_SYSTEM, CPU_STATE_IDLE, CPU_STATE_NICE
        let ticks = info.cpu_ticks
        return CPUTicks(user: UInt64(ticks.0), system: UInt64(ticks.1), idle: UInt64(ticks.2), nice: UInt64(ticks.3))
    }

    static func cpuUsage(from old: CPUTicks, to new: CPUTicks) -> CPUUsage? {
        func delta(_ a: UInt64, _ b: UInt64) -> Double { b >= a ? Double(b - a) : 0 }
        let user = delta(old.user, new.user) + delta(old.nice, new.nice)
        let system = delta(old.system, new.system)
        let idle = delta(old.idle, new.idle)
        let total = user + system + idle
        guard total > 0 else { return nil }
        return CPUUsage(user: user / total, system: system / total)
    }

    // MARK: Memory

    static func memory() -> Memory? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let pageSize = UInt64(max(sysconf(_SC_PAGESIZE), 4096))
        let internalPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let appMemory = internalPages > purgeable ? internalPages - purgeable : 0
        let used = (appMemory + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * pageSize

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let swapUsed: UInt64 = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 ? swap.xsu_used : 0

        var level: Int32 = 0
        var levelSize = MemoryLayout<Int32>.size
        _ = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &levelSize, nil, 0)
        let pressure: MemoryPressure = level >= 4 ? .critical : (level == 2 ? .warning : .normal)

        return Memory(used: used, total: ProcessInfo.processInfo.physicalMemory, swapUsed: swapUsed, pressure: pressure,
                      compressed: UInt64(stats.compressor_page_count) * pageSize,
                      cached: (UInt64(stats.external_page_count) + purgeable) * pageSize)
    }

    // MARK: Network

    /// Per-interface byte counters. macOS keeps them as 32-bit values that wrap at 4 GiB,
    /// so rates are worked out per interface with wrapping subtraction (`bytesPerSecond`).
    struct NetworkCounters {
        var interfaces: [String: (received: UInt32, sent: UInt32)]
        let time: Date

        /// Download and upload rate between two readings.
        static func bytesPerSecond(from old: NetworkCounters, to new: NetworkCounters) -> (down: Double, up: Double)? {
            let seconds = new.time.timeIntervalSince(old.time)
            guard seconds > 0.2 else { return nil }
            var down: UInt64 = 0, up: UInt64 = 0
            for (name, now) in new.interfaces {
                guard let before = old.interfaces[name] else { continue }
                down += UInt64(now.received &- before.received)
                up += UInt64(now.sent &- before.sent)
            }
            return (Double(down) / seconds, Double(up) / seconds)
        }
    }

    /// Byte counters for every active, non-loopback interface.
    static func networkCounters() -> NetworkCounters? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        var interfaces: [String: (received: UInt32, sent: UInt32)] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(bitPattern: entry.pointee.ifa_flags)
            guard let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_LINK),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let raw = entry.pointee.ifa_data
            else { continue }
            let data = raw.assumingMemoryBound(to: if_data.self).pointee
            interfaces[String(cString: entry.pointee.ifa_name)] = (data.ifi_ibytes, data.ifi_obytes)
        }
        return NetworkCounters(interfaces: interfaces, time: .now)
    }

    /// The Mac's IPv4 address on the primary interface (en0/en1…), if any.
    static func localIPv4() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en"),
                  let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET)
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }

    // MARK: Storage

    static func storage() -> Storage? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity,
              let available = values.volumeAvailableCapacityForImportantUsage
        else { return nil }
        return Storage(total: Int64(total), available: available)
    }

    // MARK: Processes

    enum ProcessSort { case cpu, memory }

    /// Top processes by CPU and by memory from a single `ps` run (no special permission needed).
    static func topProcessLists(limit: Int = 5) -> (byCPU: [TopProcess], byMemory: [TopProcess]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-Aceo", "pcpu=,rss=,comm="]
        // Utility QoS like the task waiting on it, so there's no priority inversion.
        process.qualityOfService = .utility
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return ([], []) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let ownName = ProcessInfo.processInfo.processName
        var all: [TopProcess] = []
        all.reserveCapacity(600)
        for line in (String(data: data, encoding: .utf8) ?? "").split(separator: "\n") {
            // "  12.3  45678 Safari" → cpu, rss (KiB), then the name (which may contain spaces).
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3,
                  let cpu = Double(fields[0].replacingOccurrences(of: ",", with: ".")),
                  let rss = UInt64(fields[1])
            else { continue }
            let name = fields[2].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name != "ps", name != ownName else { continue }
            all.append(TopProcess(name: name, cpuPercent: cpu, memoryBytes: rss * 1024))
        }
        let byCPU = Array(all.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(limit))
        let byMemory = Array(all.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(limit))
        return (byCPU, byMemory)
    }

    // MARK: CPU details

    /// 1, 5 and 15 minute load averages.
    static func loadAverage() -> [Double] {
        var loads = [Double](repeating: 0, count: 3)
        return getloadavg(&loads, 3) == 3 ? loads : []
    }

    /// Performance and efficiency core counts on Apple Silicon (nil on Intel).
    static func coreCounts() -> (performance: Int, efficiency: Int)? {
        func value(_ name: String) -> Int? {
            var result: Int32 = 0
            var size = MemoryLayout<Int32>.size
            return sysctlbyname(name, &result, &size, nil, 0) == 0 ? Int(result) : nil
        }
        guard let performance = value("hw.perflevel0.logicalcpu"),
              let efficiency = value("hw.perflevel1.logicalcpu") else { return nil }
        return (performance, efficiency)
    }

    static let cpuName: String = {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return "CPU" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else { return "CPU" }
        return String(cString: buffer)
    }()
}
