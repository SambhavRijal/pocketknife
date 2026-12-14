import SwiftUI
import PocketknifeKit

/// Shown under the Power grid while Keep Awake is on.
struct KeepAwakePanel: View {
    private let keepAwake = KeepAwake.shared
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(keepAwake.isActive ? "Keep Awake is on" : "Keep Awake is off")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(keepAwake.isActive ? keepAwake.remainingText : "Pick a duration")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.tint)
                    .lineLimit(1)
            }

            Picker("Mode", selection: Binding(get: { keepAwake.mode }, set: { keepAwake.mode = $0 })) {
                ForEach(KeepAwake.Mode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help(keepAwake.mode.help)

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(KeepAwake.Duration.presets, id: \.self) { preset in
                    Button(preset.label) { keepAwake.start(preset) }
                        .buttonStyle(ChipButtonStyle(isSelected: keepAwake.duration == preset))
                }
                RunningAppMenu(isSelected: {
                    if case .whileRunning = keepAwake.duration { return true }
                    return false
                }())
            }

            if keepAwake.isActive {
                Button("Turn Off") { keepAwake.stop() }
                    .buttonStyle(ChipButtonStyle(isSelected: false, isDestructive: true))
            }
        }
        .padding(12)
        .pkSurface(panel: true)
    }
}

/// "While app runs…" chip: a menu of the apps that are open right now.
private struct RunningAppMenu: View {
    let isSelected: Bool

    var body: some View {
        Menu {
            let apps = KeepAwake.runningApps()
            if apps.isEmpty {
                Text("No apps open")
            }
            ForEach(apps, id: \.processIdentifier) { app in
                Button(app.localizedName ?? "App") {
                    if let id = app.bundleIdentifier {
                        KeepAwake.shared.start(.whileRunning(bundleID: id, name: app.localizedName ?? "App"))
                    }
                }
            }
        } label: {
            Text("While app…")
                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .background(isSelected ? Appearance.shared.accentColor : Color.primary.opacity(0.08), in: Capsule())
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}

/// Right-click menu on the Keep Awake button: start with a specific duration or mode.
struct KeepAwakeContextMenu: View {
    var body: some View {
        let keepAwake = KeepAwake.shared
        ForEach(KeepAwake.Duration.presets, id: \.self) { preset in
            Button("Keep Awake for \(preset.label)") { keepAwake.start(preset) }
        }
        Divider()
        Picker("Mode", selection: Binding(get: { keepAwake.mode }, set: { keepAwake.mode = $0 })) {
            ForEach(KeepAwake.Mode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        if keepAwake.isActive {
            Divider()
            Button("Turn Off") { keepAwake.stop() }
        }
        Divider()
        Button(MenuBarPins.shared.isPinned(.keepAwake) ? "Unpin from Menu Bar" : "Pin to Menu Bar") {
            MenuBarPins.shared.toggle(.keepAwake)
        }
    }
}

struct ChipButtonStyle: ButtonStyle {
    var isSelected: Bool
    var isDestructive = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: isSelected || isDestructive ? .semibold : .regular))
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .foregroundStyle(foreground)
            .background(background.opacity(configuration.isPressed ? 0.7 : 1), in: Capsule())
            .contentShape(Rectangle())
    }

    private var foreground: Color {
        if isSelected { return .white }
        if isDestructive { return .red }
        return .primary
    }

    private var background: Color {
        if isSelected { return Appearance.shared.accentColor }
        if isDestructive { return .red.opacity(0.14) }
        return .primary.opacity(0.08)
    }
}
