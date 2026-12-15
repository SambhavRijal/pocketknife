import PocketknifeKit
import SwiftUI

/// The Dynamic Island row in the popover's Utilities tab: the main switches, one click away.
struct IslandUtilityPanel: View {
    @Bindable private var settings = IslandSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PKCard {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Show the Dynamic Island", isOn: $settings.config.enabled)
                        .toggleStyle(.switch)
                    Picker("Preset", selection: Binding(
                        get: { settings.config.matchingPreset },
                        set: { settings.apply($0) })) {
                        ForEach(IslandPreset.allCases) { Text($0.title).tag($0).disabled($0 == .custom) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
            HStack(spacing: 8) {
                Button {
                    PocketknifeHost.dismissPopover()
                    IslandCenter.shared.expand()
                } label: { Label("Open", systemImage: "capsule.fill") }
                Button {
                    PocketknifeHost.dismissPopover()
                    TimerSource.shared.startPomodoro()
                } label: { Label("Pomodoro", systemImage: "leaf.fill") }
                    .disabled(!settings.config.enabled)
                Button {
                    PocketknifeHost.dismissPopover()
                    IslandCenter.shared.expand(panel: .shelf)
                } label: { Label("Shelf", systemImage: "tray.full") }
                    .disabled(!settings.isOn(.shelf))
                Spacer()
                Button {
                    PocketknifeHost.openSettings(.dynamicIsland)
                } label: { Image(systemName: "gearshape") }
                    .help("All Dynamic Island settings")
            }
            .controlSize(.small)
        }
        .padding(12)
    }
}
