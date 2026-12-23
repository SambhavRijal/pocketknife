import AppKit
import SwiftUI
import PocketknifeKit

// The stat tabs: CPU, Memory, Network, Storage, Temperature. Each is one card.
// Whichever is showing samples every 2 s; nothing runs while the menu is closed.

/// Which stat a stat tab shows.
enum StatKind: String, CaseIterable {
    case cpu, memory, network, storage, temperature, battery

    /// What its card reads every 2 s.
    var sampleParts: SystemMonitor.Parts {
        switch self {
        case .cpu: [.cpu, .processes]
        case .memory: [.memory, .processes]
        case .network: [.network]
        case .storage: [.storage, .temperature]
        case .temperature: [.temperature]
        case .battery: []
        }
    }
}

/// The card for a stat tab.
struct StatTabView: View {
    let kind: StatKind

    var body: some View {
        VStack(spacing: 8) {
            if kind == .battery {
                BatteryCardView() // samples itself every 5 s
            } else {
                systemStats
            }
            Button {
                ActivityMonitor.open(kind)
            } label: {
                Label("Open Activity Monitor", systemImage: "waveform.path.ecg")
            }
            .buttonStyle(ChipButtonStyle(isSelected: false))
            .help("See every process in Activity Monitor")
        }
    }

    private var systemStats: some View {
        Group {
            switch kind {
            case .cpu: CPUStatsCard()
            case .memory: MemoryStatsCard()
            case .network: NetworkStatsCard()
            case .storage: StorageStatsCard()
            case .temperature: TemperatureStatsCard()
            case .battery: EmptyView()
            }
        }
        .task {
            let parts = kind.sampleParts
            while !Task.isCancelled {
                await SystemMonitor.shared.sample(parts)
                try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(500))
            }
        }
    }
}

// MARK: - CPU

private struct CPUStatsCard: View {
    private let monitor = SystemMonitor.shared

    var body: some View {
        let cpu = monitor.cpu
        PKCard {
            PKCardSection("Usage") {
                HStack(alignment: .firstTextBaseline) {
                    Text(cpu.map { StatFormat.percent($0.total) } ?? "–")
                        .font(.system(size: 26, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.blue)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        legend("User", cpu.map { StatFormat.percent($0.user) }, .blue)
                        legend("System", cpu.map { StatFormat.percent($0.system) }, .red)
                    }
                }
                PKChart(values: monitor.cpuHistory, color: .blue, capacity: SystemMonitor.historyLength, height: 46)
            }
            PKDivider()
            PKCardSection("Processor") {
                VStack(spacing: 4) {
                    PKDetailRow(title: "Chip", value: SystemStats.cpuName)
                    if let cores = Self.cores {
                        PKDetailRow(title: "Cores", value: "\(cores.performance) performance · \(cores.efficiency) efficiency")
                    } else {
                        PKDetailRow(title: "Cores", value: "\(ProcessInfo.processInfo.activeProcessorCount)")
                    }
                    if monitor.loadAverage.count == 3 {
                        PKDetailRow(title: "Load (1 · 5 · 15 min)",
                                    value: monitor.loadAverage.map { String(format: "%.2f", $0) }.joined(separator: " · "))
                    }
                    PKDetailRow(title: "Uptime", value: StatFormat.uptime)
                }
            }
            if !monitor.topProcesses.isEmpty {
                PKDivider()
                PKCardSection("Top processes") {
                    ProcessList(processes: monitor.topProcesses) { process in
                        Text(String(format: "%.0f%%", process.cpuPercent))
                            .foregroundStyle(process.cpuPercent > 80 ? Color.orange : Color.primary)
                    }
                }
            }
        }
    }

    private static let cores = SystemStats.coreCounts()

    private func legend(_ title: String, _ value: String?, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title).foregroundStyle(.secondary)
            Text(value ?? "–").fontWeight(.semibold).monospacedDigit()
        }
        .font(.system(size: 11))
    }
}

// MARK: - Memory

private struct MemoryStatsCard: View {
    private let monitor = SystemMonitor.shared

    var body: some View {
        let memory = monitor.memory
        PKCard {
            PKCardSection("Memory") {
                HStack(alignment: .firstTextBaseline) {
                    Text(memory.map { StatFormat.percent($0.fraction) } ?? "–")
                        .font(.system(size: 26, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.teal)
                    Spacer()
                    if let memory {
                        PKBadge(text: memory.pressure.title, color: StatFormat.pressureColor(memory.pressure))
                    }
                }
                PKMeter(fraction: memory?.fraction ?? 0, color: .teal, height: 7)
                if let memory {
                    Text("\(StatFormat.memory(memory.used)) of \(StatFormat.memory(memory.total)) used")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                PKChart(values: monitor.memoryHistory, color: .teal, capacity: SystemMonitor.historyLength, height: 40)
            }
            if let memory {
                PKDivider()
                PKCardSection("Breakdown") {
                    VStack(spacing: 4) {
                        PKDetailRow(title: "Compressed", value: StatFormat.memory(memory.compressed))
                        PKDetailRow(title: "Cached files", value: StatFormat.memory(memory.cached))
                        PKDetailRow(title: "Swap used", value: StatFormat.memory(memory.swapUsed))
                        PKDetailRow(title: "Available", value: StatFormat.memory(memory.total > memory.used ? memory.total - memory.used : 0))
                    }
                }
            }
            if !monitor.topMemoryProcesses.isEmpty {
                PKDivider()
                PKCardSection("Top processes") {
                    ProcessList(processes: monitor.topMemoryProcesses) { process in
                        Text(StatFormat.memory(process.memoryBytes))
                    }
                }
            }
        }
    }
}

// MARK: - Network

private struct NetworkStatsCard: View {
    private let monitor = SystemMonitor.shared

    var body: some View {
        PKCard {
            PKCardSection("Network") {
                HStack(spacing: 0) {
                    rate(symbol: "arrow.down", color: .blue, value: monitor.networkDown, label: "Download")
                    Rectangle().fill(.quaternary).frame(width: 0.7, height: 30).padding(.horizontal, 10)
                    rate(symbol: "arrow.up", color: .green, value: monitor.networkUp, label: "Upload")
                }
                PKChart(
                    series: [.init(values: monitor.downHistory, color: .blue), .init(values: monitor.upHistory, color: .green)],
                    capacity: SystemMonitor.historyLength,
                    height: 50,
                    scaleLabel: { SystemMonitor.rate($0) }
                )
            }
            PKDivider()
            PKCardSection("Details") {
                VStack(spacing: 4) {
                    PKDetailRow(title: "Downloaded this session", value: StatFormat.file(monitor.sessionDown))
                    PKDetailRow(title: "Uploaded this session", value: StatFormat.file(monitor.sessionUp))
                    PKDetailRow(title: "Peak download", value: SystemMonitor.rate(monitor.downHistory.max() ?? 0))
                    PKDetailRow(title: "Peak upload", value: SystemMonitor.rate(monitor.upHistory.max() ?? 0))
                    PKDetailRow(title: "Local IPv4", value: monitor.localIP ?? "Not connected")
                }
            }
        }
    }

    private func rate(symbol: String, color: Color, value: Double, label: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(color)
                .padding(.top, 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(SystemMonitor.rate(value))
                    .font(.system(size: 17, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Storage

private struct StorageStatsCard: View {
    private let monitor = SystemMonitor.shared

    var body: some View {
        let storage = monitor.storage
        let fraction = storage?.fraction ?? 0
        let color: Color = fraction > 0.9 ? .orange : .indigo
        PKCard {
            PKCardSection {
                HStack(spacing: 10) {
                    Image(systemName: "internaldrive.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(color)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Self.volumeName).font(.system(size: 13, weight: .semibold))
                        Text("Startup disk").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(StatFormat.percent(fraction))
                        .font(.system(size: 22, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(color)
                }
                PKMeter(fraction: fraction, color: color, height: 8)
                if let storage {
                    HStack {
                        Text("\(StatFormat.file(Double(storage.used))) used")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(StatFormat.file(Double(storage.available))) available")
                            .fontWeight(.semibold)
                    }
                    .font(.system(size: 11))
                    .monospacedDigit()
                }
            }
            if let storage {
                PKDivider()
                PKCardSection("Details") {
                    VStack(spacing: 4) {
                        PKDetailRow(title: "Capacity", value: StatFormat.file(Double(storage.total)))
                        PKDetailRow(title: "Used", value: StatFormat.file(Double(storage.used)))
                        PKDetailRow(title: "Available", value: StatFormat.file(Double(storage.available)))
                        if let ssd = monitor.temperatures?.ssd {
                            PKDetailRow(title: "SSD temperature", value: StatFormat.celsius(ssd))
                        }
                    }
                }
            }
            PKDivider()
            PKCardSection {
                Button {
                    MenuBarPopover.dismiss()
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/"))
                } label: {
                    Label("Open in Finder", systemImage: "folder")
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 24)
                        .panelCard(cornerRadius: 7)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PKPressStyle())
            }
        }
    }

    private static let volumeName: String = {
        (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName ?? "Macintosh HD"
    }()
}

// MARK: - Temperature

private struct TemperatureStatsCard: View {
    private let monitor = SystemMonitor.shared

    var body: some View {
        let reading = monitor.temperatures
        let state = monitor.thermalState
        PKCard {
            PKCardSection("Temperatures") {
                if let reading {
                    HStack(spacing: 8) {
                        if let cpu = reading.cpu {
                            PKMiniStat(symbol: "cpu", title: "CPU", value: StatFormat.celsius(cpu), color: StatFormat.heatColor(cpu))
                        }
                        if let hottest = reading.cpuMax {
                            PKMiniStat(symbol: "flame", title: "Hottest", value: StatFormat.celsius(hottest), color: StatFormat.heatColor(hottest))
                        }
                        if let battery = reading.battery {
                            PKMiniStat(symbol: "battery.75", title: "Battery", value: StatFormat.celsius(battery), color: StatFormat.heatColor(battery, warm: 35, hot: 42))
                        }
                    }
                    if let ssd = reading.ssd {
                        PKStatRow(symbol: "internaldrive", color: .indigo, title: "SSD", value: StatFormat.celsius(ssd),
                                  valueColor: StatFormat.heatColor(ssd, warm: 55, hot: 70))
                    }
                } else {
                    Text("This Mac doesn't expose temperature sensors. Showing macOS's thermal state instead.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !monitor.temperatureHistory.isEmpty {
                PKDivider()
                PKCardSection("CPU over time") {
                    PKChart(values: monitor.temperatureHistory, color: .orange, capacity: SystemMonitor.historyLength,
                            maximum: 110, height: 46, scaleLabel: { "\(Int($0)) °C" })
                    if let low = monitor.temperatureHistory.min(), let high = monitor.temperatureHistory.max() {
                        PKDetailRow(title: "Range", value: "\(StatFormat.celsius(low)) – \(StatFormat.celsius(high))")
                    }
                }
            }
            PKDivider()
            PKCardSection {
                PKStatRow(symbol: "thermometer.medium", color: StatFormat.thermalColor(state), title: "Thermal state",
                          subtitle: state == .nominal ? "No throttling" : "macOS may slow the Mac to cool it",
                          value: SystemMonitor.thermalTitle(state), valueColor: StatFormat.thermalColor(state))
            }
        }
    }
}

// MARK: - Shared pieces

private struct ProcessList<Value: View>: View {
    let processes: [SystemStats.TopProcess]
    let value: (SystemStats.TopProcess) -> Value

    init(processes: [SystemStats.TopProcess], @ViewBuilder value: @escaping (SystemStats.TopProcess) -> Value) {
        self.processes = processes
        self.value = value
    }

    var body: some View {
        VStack(spacing: 5) {
            ForEach(processes) { process in
                HStack(spacing: 8) {
                    Text(process.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    value(process)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }
                .font(.system(size: 11.5))
            }
        }
    }
}

enum StatFormat {
    static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    static func celsius(_ value: Double) -> String {
        "\(Int(value.rounded())) °C"
    }

    static func memory(_ bytes: UInt64) -> String {
        SystemMonitor.bytes(bytes, style: .memory)
    }

    static func file(_ bytes: Double) -> String {
        SystemMonitor.bytes(UInt64(max(0, bytes)), style: .file)
    }

    static var uptime: String {
        let seconds = Int(ProcessInfo.processInfo.systemUptime)
        let days = seconds / 86_400, hours = (seconds % 86_400) / 3600, minutes = (seconds % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h \(minutes)m" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    /// Green when cool, orange when warm, red when hot.
    static func heatColor(_ value: Double, warm: Double = 70, hot: Double = 90) -> Color {
        if value >= hot { return .red }
        if value >= warm { return .orange }
        return .green
    }

    static func pressureColor(_ pressure: SystemStats.MemoryPressure) -> Color {
        switch pressure {
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        }
    }

    static func thermalColor(_ state: ProcessInfo.ThermalState) -> Color {
        switch state {
        case .fair: .orange
        case .serious, .critical: .red
        default: .green
        }
    }
}

/// Opens Activity Monitor, on the tab that matches the stat when it isn't already running.
enum ActivityMonitor {
    private static let bundleID = "com.apple.ActivityMonitor"

    @MainActor
    static func open(_ kind: StatKind) {
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            // Activity Monitor reopens on the tab saved here: CPU, Memory, Energy, Disk, Network.
            let tab: Int = switch kind {
            case .cpu, .temperature: 0
            case .memory: 1
            case .battery: 2
            case .storage: 3
            case .network: 4
            }
            CFPreferencesSetAppValue("SelectedTab" as CFString, NSNumber(value: tab), bundleID as CFString)
            CFPreferencesAppSynchronize(bundleID as CFString)
        }
        MenuBarPopover.dismiss()
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
