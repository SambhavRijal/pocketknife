import AppKit

/// Single entry point for launching a tool, from the popover or a global hotkey.
@MainActor
final class ToolRunner {
    static let shared = ToolRunner()

    enum Source {
        case menu
        case hotkey
    }

    private init() {}

    func run(_ tool: ToolID, from source: Source) {
        guard ToolSettings.shared.isEnabled(tool) else {
            if source == .hotkey {
                Toast.shared.show("\(tool.title) is turned off", message: "Enable it in Pocketknife Settings ▸ Tools", symbol: "nosign")
            }
            return
        }

        if source == .menu && tool.dismissesMenu {
            MenuBarPopover.dismiss()
        }

        Task {
            guard await Permissions.shared.ensure(tool.requiredPermissions, for: tool) else { return }
            perform(tool, from: source)
        }
    }

    private func perform(_ tool: ToolID, from source: Source) {
        switch tool {
        case .grabText:
            Task { await GrabText.run() }

        case .pinToScreen:
            Task { await PinManager.shared.pinRegion() }

        case .screenRuler:
            ScreenRuler.shared.start()

        case .cameraMirror:
            CameraMirror.shared.toggle(anchor: source == .menu ? MenuBarPopover.lastFrame : nil)

        case .systemMonitor:
            if source == .menu {
                AppState.shared.requestedTab = "cpu" // the stat tabs replace the old System card
            } else {
                Task {
                    let summary = await SystemMonitor.shared.summary()
                    Toast.shared.show("System", message: summary, symbol: "cpu", duration: 4)
                }
            }

        case .colorPicker:
            ColorPickerTool.shared.pick()

        case .scanQR:
            QRScannerWindow.show(joinMode: false)

        case .wifiPassword:
            WiFiPasswordWindow.show()

        case .joinWiFi:
            QRScannerWindow.show(joinMode: true)

        case .cleanKeyboard:
            CleaningSession.shared.start(.keyboard)

        case .cleanScreen:
            CleaningSession.shared.start(.screen)

        case .keepAwake:
            let keepAwake = KeepAwake.shared
            keepAwake.toggle()
            if source == .hotkey {
                Toast.shared.show(
                    keepAwake.isActive ? "Keep Awake on" : "Keep Awake off",
                    message: keepAwake.isActive ? "\(keepAwake.mode.title) · \(keepAwake.duration.label)" : "Your Mac can sleep normally again.",
                    symbol: keepAwake.isActive ? "mug.fill" : "mug"
                )
            }

        case .lidClosedAwake:
            if source == .menu && !LidAwake.shared.isActive {
                MenuBarPopover.dismiss() // the confirmation alert shouldn't sit behind the popover
            }
            LidAwake.shared.toggle()

        case .batteryHealth:
            if source == .menu {
                AppState.shared.requestedTab = "battery"
            } else if let info = BatteryInfo.read() {
                Toast.shared.show(
                    "Battery health \(info.healthPercent.map { "\($0)%" } ?? "unknown")",
                    message: "\(info.condition) · \(info.cycleCount.map { "\($0) cycles" } ?? "cycles unknown") · \(info.chargingState)",
                    symbol: "battery.100"
                )
            } else {
                Toast.shared.show("No battery", message: "This Mac doesn't have one.", symbol: "powerplug")
            }
        }
    }
}
