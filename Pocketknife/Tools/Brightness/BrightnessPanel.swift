import SwiftUI
import PocketknifeKit

/// The Display tab: a brightness slider for every connected display.
struct BrightnessPanel: View {
    private let controller = BrightnessController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PKCard {
                PKCardSection("Displays", accessory: { syncToggle }) {
                    if controller.displays.isEmpty {
                        Label("No displays found", systemImage: "display.trianglebadge.exclamationmark")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(controller.displays) { display in
                    PKDivider()
                    PKCardSection {
                        BrightnessRow(display: display)
                    }
                }
            }

            if controller.displays.contains(where: { $0.method == .software }) {
                softwareNote
            }
        }
        .pkAccent()
        .onAppear { controller.start() }
        .task {
            // Follow changes made with the brightness keys or Control Center.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                controller.refreshAppleLevels()
            }
        }
    }

    private var syncToggle: some View {
        Toggle("Sync all", isOn: Binding(get: { controller.syncAll }, set: { controller.setSyncAll($0) }))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .font(.system(size: 11))
            .disabled(controller.displays.count < 2)
            .help("Move every display's brightness together")
    }

    private var softwareNote: some View {
        PKCard {
            PKCardSection {
                Label {
                    Text("Software dimming darkens the picture, not the backlight. It's undone when Pocketknife quits.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "info.circle.fill").foregroundStyle(.orange)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)

                Button("Reset Software Dimming") { controller.restoreAll() }
                    .buttonStyle(ChipButtonStyle(isSelected: false))
            }
        }
    }
}

/// One display: icon, name, method, percentage and its slider.
private struct BrightnessRow: View {
    let display: BrightnessController.Display

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 9) {
                Image(systemName: display.isBuiltIn ? "laptopcomputer" : "display")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(display.isBuiltIn ? Color.orange : Color.blue)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(display.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if display.isBuiltIn || display.method == .checking || display.method == .appleNative {
                    PKBadge(text: badge.text, color: badge.color)
                } else {
                    // External monitors: let the user pick hardware (DDC/CI) or software dimming,
                    // for monitors that accept DDC but don't react to it.
                    Menu {
                        let controller = BrightnessController.shared
                        let hardwareOnly = controller.usesHardwareOnly(display)
                        Button {
                            controller.setHardwareOnly(true, for: display.id)
                        } label: {
                            Text(display.method == .ddc && hardwareOnly ? "✓ Backlight only" : "Backlight only")
                        }
                        Button {
                            controller.setHardwareOnly(false, for: display.id)
                        } label: {
                            Text(display.method == .ddc && !hardwareOnly ? "✓ Backlight + software dimming" : "Backlight + software dimming")
                        }
                        Button {
                            controller.setUseSoftware(true, for: display.id)
                        } label: {
                            Text(display.method == .software ? "✓ Software dimming only" : "Software dimming only")
                        }
                    } label: {
                        HStack(spacing: 2) {
                            PKBadge(text: badge.text, color: badge.color)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Choose how this monitor is dimmed")
                }
                Text(display.method == .checking ? "–" : "\(Int((display.level * 100).rounded()))%")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .frame(minWidth: 36, alignment: .trailing)
            }

            HStack(spacing: 8) {
                Image(systemName: "sun.min.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Slider(value: Binding(get: { display.level },
                                      set: { BrightnessController.shared.setLevel($0, for: display.id) }),
                       in: 0...1)
                    .controlSize(.small)
                    .disabled(display.method == .checking)
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.yellow)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(display.name) brightness")
    }

    private var detail: String {
        switch display.method {
        case .checking: return "Checking for DDC/CI…"
        case .appleNative: return display.isBuiltIn ? "Built-in backlight" : "Apple display backlight"
        case .ddc:
            return BrightnessController.shared.usesHardwareOnly(display) ? "Backlight (DDC/CI)" : "Backlight + software dimming"
        case .software: return "Software dimming"
        }
    }

    private var badge: (text: String, color: Color) {
        switch display.method {
        case .checking: return ("Checking", .gray)
        case .appleNative, .ddc: return ("Hardware", .green)
        case .software: return ("Software", .orange)
        }
    }
}
