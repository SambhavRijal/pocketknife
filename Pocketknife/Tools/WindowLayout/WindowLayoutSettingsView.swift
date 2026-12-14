import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

/// Settings pane for Window Layout: shortcuts, edge snapping and gaps.
struct WindowLayoutSettingsView: View {
    private let manager = WindowLayoutManager.shared
    private let permissions = Permissions.shared

    var body: some View {
        Form {
            if !permissions.isGranted(.accessibility) {
                Section {
                    HStack(spacing: 10) {
                        WLSettingsIcon(symbol: "accessibility", color: .orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Accessibility access needed")
                            Text("Window Layout moves other apps' windows with Accessibility.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button("Grant Access…") { manager.requestAccess() }
                    }
                }
            }

            Section {
                Toggle("Enable keyboard shortcuts", isOn: Binding(
                    get: { manager.shortcutsEnabled },
                    set: { manager.shortcutsEnabled = $0 }
                ))
            } footer: {
                Text("Shortcuts act on the focused window of the app in front.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(WindowLayout.Category.allCases) { category in
                Section(category.rawValue) {
                    ForEach(category.layouts) { layout in
                        WLShortcutRow(layout: layout, color: category.color, enabled: manager.shortcutsEnabled)
                    }
                }
            }

            Section {
                HStack {
                    Spacer()
                    Button("Restore Default Shortcuts") { manager.resetShortcuts() }
                }
            }

            Section("Snapping") {
                Toggle(isOn: Binding(
                    get: { manager.edgeSnappingEnabled },
                    set: { manager.edgeSnappingEnabled = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Snap windows to screen edges")
                        Text("Drag a window to the left or right edge for a half, the top for maximize, or a corner for a quarter.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent {
                    HStack(spacing: 10) {
                        Slider(value: Binding(
                            get: { manager.gap },
                            set: { manager.gap = $0.rounded() }
                        ), in: 0...24, step: 2)
                        .frame(width: 180)
                        Text("\(Int(manager.gap)) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Gap between windows")
                        Text("Space around snapped windows and between neighbours.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { permissions.refresh() }
    }
}

private struct WLShortcutRow: View {
    let layout: WindowLayout
    let color: Color
    let enabled: Bool

    var body: some View {
        HStack(spacing: 10) {
            WLLayoutDiagram(layout: layout, color: color)
                .frame(width: 30, height: 19)
            Text(layout.title)
            Spacer(minLength: 8)
            KeyboardShortcuts.Recorder(for: layout.shortcutName)
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.4)
        }
    }
}

/// White symbol on a rounded coloured square, like the other settings rows.
private struct WLSettingsIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(color.gradient)
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
    }
}
