import Foundation
import Observation
import PocketknifeKit

/// Samples system stats while a stat card or pin needs them (nothing runs otherwise).
@Observable
@MainActor
final class SystemMonitor {
    static let shared = SystemMonitor()

    static let historyLength = 60 // 2 minutes at one sample every 2 s

    private(set) var cpu: SystemStats.CPUUsage?
    /// CPU load 0...1, oldest first.
    private(set) var cpuHistory: [Double] = []
    private(set) var memory: SystemStats.Memory?
    /// Memory used 0...1, oldest first.
    private(set) var memoryHistory: [Double] = []
    /// Bytes per second, latest reading.
    private(set) var networkDown: Double = 0
    private(set) var networkUp: Double = 0
    /// Bytes per second, oldest first.
    private(set) var downHistory: [Double] = []
    private(set) var upHistory: [Double] = []
    /// Bytes moved since the card was first opened this launch.
    private(set) var sessionDown: Double = 0
    private(set) var sessionUp: Double = 0
    private(set) var localIP: String?
    private(set) var storage: SystemStats.Storage?
    private(set) var temperatures: TemperatureSensors.Reading?
    private(set) var thermalState: ProcessInfo.ThermalState = .nominal
    private(set) var topProcesses: [SystemStats.TopProcess] = []
    private(set) var topMemoryProcesses: [SystemStats.TopProcess] = []
    /// Average CPU temperature in °C, oldest first.
    private(set) var temperatureHistory: [Double] = []
    private(set) var loadAverage: [Double] = []

    @ObservationIgnored private var previousTicks: SystemStats.CPUTicks?
    @ObservationIgnored private var previousNetwork: SystemStats.NetworkCounters?
    @ObservationIgnored private let sensors = TemperatureSensors()

    private init() {}

    var temperatureSensorsAvailable: Bool { sensors.isAvailable }

    /// What a sample reads. Each stat card and menu bar pin asks only for what it shows, so an
    /// open Network card never touches the temperature sensors or spawns `ps`.
    struct Parts: OptionSet {
        let rawValue: Int
        static let cpu = Parts(rawValue: 1 << 0)
        static let memory = Parts(rawValue: 1 << 1)
        static let network = Parts(rawValue: 1 << 2)
        static let storage = Parts(rawValue: 1 << 3)
        static let temperature = Parts(rawValue: 1 << 4)
        /// Top processes by CPU and memory (one `ps` run).
        static let processes = Parts(rawValue: 1 << 5)
        static let all: Parts = [.cpu, .memory, .network, .storage, .temperature, .processes]
    }

    /// When each part was last read, so pins skip what an open card just sampled.
    @ObservationIgnored private var sampledAt: [Int: Date] = [:]

    /// The parts that haven't been read in the last `seconds`.
    func stale(_ parts: Parts, olderThan seconds: TimeInterval) -> Parts {
        var result: Parts = []
        for bit in 0..<6 {
            let part = Parts(rawValue: 1 << bit)
            guard parts.contains(part) else { continue }
            if Date.now.timeIntervalSince(sampledAt[part.rawValue] ?? .distantPast) > seconds {
                result.insert(part)
            }
        }
        return result
    }

    /// Takes one reading of the given parts, off the main thread.
    func sample(_ parts: Parts = .all) async {
        guard !parts.isEmpty else { return }
        let sensors = sensors
        let snapshot = await Task.detached(priority: .utility) {
            (
                ticks: parts.contains(.cpu) ? SystemStats.cpuTicks() : nil,
                load: parts.contains(.cpu) ? SystemStats.loadAverage() : nil,
                memory: parts.contains(.memory) ? SystemStats.memory() : nil,
                storage: parts.contains(.storage) ? SystemStats.storage() : nil,
                network: parts.contains(.network) ? SystemStats.networkCounters() : nil,
                ip: parts.contains(.network) ? SystemStats.localIPv4() : nil,
                temperatures: parts.contains(.temperature) ? sensors.read() : nil,
                top: parts.contains(.processes) ? SystemStats.topProcessLists(limit: 5) : nil
            )
        }.value

        if let ticks = snapshot.ticks {
            if let previousTicks, let usage = SystemStats.cpuUsage(from: previousTicks, to: ticks) {
                cpu = usage
                cpuHistory.appendCapped(usage.total, capacity: Self.historyLength)
            }
            previousTicks = ticks
        }
        if let load = snapshot.load { loadAverage = load }
        if parts.contains(.memory) {
            memory = snapshot.memory
            if let memory = snapshot.memory {
                memoryHistory.appendCapped(memory.fraction, capacity: Self.historyLength)
            }
        }
        if parts.contains(.network) {
            if let network = snapshot.network {
                // Skip the first reading after a long gap: that isn't "live".
                if let previousNetwork, network.time.timeIntervalSince(previousNetwork.time) < 10,
                   let rate = SystemStats.NetworkCounters.bytesPerSecond(from: previousNetwork, to: network) {
                    networkDown = rate.down
                    networkUp = rate.up
                    downHistory.appendCapped(rate.down, capacity: Self.historyLength)
                    upHistory.appendCapped(rate.up, capacity: Self.historyLength)
                    let seconds = network.time.timeIntervalSince(previousNetwork.time)
                    sessionDown += rate.down * seconds
                    sessionUp += rate.up * seconds
                }
                previousNetwork = network
            }
            if localIP != snapshot.ip { localIP = snapshot.ip }
        }
        if parts.contains(.storage) { storage = snapshot.storage }
        if parts.contains(.temperature) {
            temperatures = snapshot.temperatures
            if let cpuTemperature = snapshot.temperatures?.cpu {
                temperatureHistory.appendCapped(cpuTemperature, capacity: Self.historyLength)
            }
            let state = ProcessInfo.processInfo.thermalState
            if thermalState != state { thermalState = state }
        }
        if let top = snapshot.top {
            topProcesses = top.byCPU
            topMemoryProcesses = top.byMemory
        }
        let now = Date.now
        for bit in 0..<6 where parts.contains(Parts(rawValue: 1 << bit)) {
            sampledAt[1 << bit] = now
        }
    }

    /// One-line summary for the hotkey toast.
    func summary() async -> String {
        let wanted: Parts = [.cpu, .memory, .storage, .temperature]
        if previousTicks == nil {
            await sample(wanted)
            try? await Task.sleep(for: .milliseconds(600))
        }
        await sample(wanted)

        var parts: [String] = []
        if let cpu { parts.append("CPU \(Int((cpu.total * 100).rounded()))%") }
        if let memory {
            parts.append("Memory \(Int((memory.fraction * 100).rounded()))% (\(Self.bytes(memory.used, style: .memory)) of \(Self.bytes(memory.total, style: .memory)))")
        }
        if let storage { parts.append("\(Self.bytes(UInt64(storage.available), style: .file)) free") }
        if let temperature = temperatures?.cpu {
            parts.append("\(Int(temperature.rounded())) °C")
        }
        return parts.joined(separator: " · ")
    }

    nonisolated static func bytes(_ value: UInt64, style: ByteCountFormatter.CountStyle) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: style)
    }

    /// "558 KB/s"
    nonisolated static func rate(_ bytesPerSecond: Double) -> String {
        bytes(UInt64(max(0, bytesPerSecond)), style: .file) + "/s"
    }

    static func thermalTitle(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "Normal"
        case .fair: "Warm"
        case .serious: "Hot"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
    }
}
