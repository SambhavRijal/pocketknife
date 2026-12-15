import AppKit
import Darwin
import Observation

/// Flags an app that keeps a CPU core busy for minutes, with a Quit button. Helpers are counted
/// with their app (all of Chrome is one line). The only feature that samples on a timer: every
/// 30 seconds, with slack so macOS can batch the wake-ups, and only while switched on.
@Observable
@MainActor
final class RunawaySource: IslandSource {
    static let shared = RunawaySource()

    let name = "Runaway apps"
    private(set) var status: SourceStatus = .off

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastCPU: [pid_t: UInt64] = [:]
    @ObservationIgnored private var lastSample: TimeInterval = 0
    @ObservationIgnored private var hotSince: [String: Date] = [:]
    @ObservationIgnored private var flagged: Set<String> = []
    /// Mach time units → nanoseconds (not 1:1 on Apple silicon).
    private static let timebase: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom)
    }()

    private init() {}

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { RunawaySource.shared.sample() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        sample()
        status = .running
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        lastCPU = [:]
        hotSince = [:]
        flagged = []
        status = .off
        IslandCenter.shared.end(kind: .runaway)
    }

    private func sample() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastSample
        var current: [pid_t: UInt64] = [:]
        var perApp: [String: Double] = [:]

        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        for pid in pids.prefix(Int(max(0, filled))) where pid > 0 {
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { continue }
            let total = info.pti_total_user + info.pti_total_system
            current[pid] = total
            guard lastSample > 0, elapsed > 0, let previous = lastCPU[pid], total >= previous else { continue }
            let seconds = Double(total - previous) * Self.timebase / 1_000_000_000
            let percent = seconds / elapsed * 100
            guard percent > 1, let key = Self.appKey(for: pid) else { continue }
            perApp[key, default: 0] += percent
        }
        lastCPU = current
        lastSample = now

        let options = IslandSettings.shared.config.runaway
        let date = Date()
        for (key, percent) in perApp {
            let name = Self.displayName(for: key)
            guard !options.ignoredApps.contains(name) else { continue }
            if percent >= options.cpuPercent {
                let since = hotSince[key] ?? date
                hotSince[key] = since
                if date.timeIntervalSince(since) >= options.minutes * 60 {
                    flag(key, name: name, percent: percent)
                }
            }
        }
        for key in hotSince.keys where (perApp[key] ?? 0) < options.cpuPercent {
            hotSince[key] = nil
            if flagged.remove(key) != nil { IslandCenter.shared.end(id: "runaway:\(key)") }
        }
    }

    private func flag(_ key: String, name: String, percent: Double) {
        flagged.insert(key)
        IslandCenter.shared.show(IslandActivity(
            id: "runaway:\(key)", kind: .runaway,
            leading: key.hasSuffix(".app") ? .appIcon(key) : .symbol("flame.fill", .red),
            trailing: .text("\(Int(percent.rounded()))%", .red),
            title: "\(name) is using a lot of CPU",
            subtitle: "\(Int(percent.rounded()))% for over \(Int(IslandSettings.shared.config.runaway.minutes)) min",
            isTransient: false,
            actions: [
                IslandAction(id: "quit", title: "Quit", symbol: "xmark.octagon.fill", isProminent: true) {
                    let apps = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == key }
                    apps.forEach { $0.terminate() }
                    IslandCenter.shared.end(id: "runaway:\(key)")
                },
                IslandAction(id: "ignore", title: "Ignore", symbol: "eye.slash") {
                    var config = IslandSettings.shared.config
                    config.runaway.ignoredApps.append(name)
                    IslandSettings.shared.config = config
                    IslandCenter.shared.end(id: "runaway:\(key)")
                },
            ]))
    }

    /// The .app a process belongs to (so helpers count with their app), or its executable name.
    private static func appKey(for pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(cString: buffer)
        if let range = path.range(of: ".app/") {
            return String(path[..<range.lowerBound]) + ".app"
        }
        return path
    }

    private static func displayName(for key: String) -> String {
        let last = (key as NSString).lastPathComponent
        return key.hasSuffix(".app") ? (last as NSString).deletingPathExtension : last
    }
}
