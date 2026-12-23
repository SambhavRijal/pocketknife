import AppKit
import SwiftUI
import PocketknifeKit

/// Settings ▸ Appearance, modelled on System Settings ▸ Appearance:
/// Auto / Light / Dark thumbnails, plus how the tools are laid out in the menu.
/// Accent colour and transparency are deliberately not duplicated here; they follow macOS.
struct AppearanceSettingsView: View {
    private let appearance = Appearance.shared

    var body: some View {
        Form {
            Section {
                HStack(spacing: 18) {
                    ForEach(Appearance.Theme.allCases) { theme in
                        ThemeChoice(theme: theme, isSelected: appearance.theme == theme) {
                            appearance.theme = theme
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            } header: {
                Text("Appearance")
            } footer: {
                HStack(alignment: .firstTextBaseline) {
                    Text("Accent colour, Liquid Glass and transparency follow System Settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Appearance Settings…") {
                        NSWorkspace.shared.open(Appearance.systemAppearanceSettingsURL)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            Section("Menu") {
                Picker("Tool layout", selection: Binding(get: { appearance.layout }, set: { appearance.layout = $0 })) {
                    ForEach(Appearance.Layout.allCases) { layout in
                        Text(layout.title).tag(layout)
                    }
                }
                .pickerStyle(.segmented)
                Text(appearance.layout.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                LayoutPreview()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }

            Section {
                Toggle("Show Nepali date at the top of the menu", isOn: Binding(
                    get: { appearance.showsNepaliDate },
                    set: { appearance.showsNepaliDate = $0 }
                ))
                Picker("Script", selection: Binding(get: { appearance.nepaliDateScript }, set: { appearance.nepaliDateScript = $0 })) {
                    ForEach(Appearance.DateScript.allCases) { script in
                        Text(script.title).tag(script)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(!appearance.showsNepaliDate)
                LabeledContent("Text size") {
                    HStack(spacing: 8) {
                        Text("अ").font(.system(size: 11))
                        Slider(
                            value: Binding(get: { appearance.nepaliDateSize }, set: { appearance.nepaliDateSize = $0.rounded() }),
                            in: Appearance.nepaliDateSizeRange,
                            step: 1
                        )
                        .frame(maxWidth: 200)
                        Text("अ").font(.system(size: 18))
                        Text("\(Int(appearance.nepaliDateSize)) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                        Button("Reset") { appearance.nepaliDateSize = Appearance.defaultNepaliDateSize }
                            .controlSize(.small)
                            .disabled(appearance.nepaliDateSize == Appearance.defaultNepaliDateSize)
                    }
                }
                .disabled(!appearance.showsNepaliDate)
                if appearance.showsNepaliDate, let today = NepaliDate() {
                    let nepali = appearance.nepaliDateScript == .nepali
                    HStack {
                        Text("Preview")
                            .foregroundStyle(.secondary)
                        Spacer()
                        (Text((nepali ? today.weekdayNameNepali : today.weekdayName) + ", ").foregroundStyle(.secondary)
                            + Text(nepali ? today.nepaliString : today.englishString).fontWeight(.medium))
                            .font(.system(size: appearance.nepaliDateSize))
                            .lineLimit(1)
                    }
                }
            } header: {
                Text("Nepali Date")
            } footer: {
                if let today = NepaliDate() {
                    Text("Today is \(today.weekdayName), \(today.englishString) B.S. (\(today.nepaliString)).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            WeatherSettingsSection()

            MenuBarItemsSection()
        }
        .formStyle(.grouped)
    }
}

/// Settings ▸ Appearance ▸ Weather: the chip in the top-right of the menu.
private struct WeatherSettingsSection: View {
    private let weather = WeatherService.shared
    @State private var city = WeatherService.shared.cityQuery
    @State private var message: String?
    @State private var isSearching = false

    var body: some View {
        Section {
            Toggle("Show weather at the top of the menu", isOn: Binding(
                get: { weather.isEnabled },
                set: { weather.isEnabled = $0 }
            ))
            LabeledContent("City") {
                HStack(spacing: 8) {
                    TextField("City", text: $city, prompt: Text("Kathmandu"))
                        .labelsHidden()
                        .frame(maxWidth: 180)
                        .onSubmit(lookUp)
                    Button("Set", action: lookUp)
                        .disabled(isSearching || city.trimmingCharacters(in: .whitespaces).isEmpty)
                    if isSearching { ProgressView().controlSize(.small) }
                }
            }
            .disabled(!weather.isEnabled)
            Picker("Units", selection: Binding(get: { weather.unit }, set: { weather.unit = $0 })) {
                ForEach(WeatherService.Unit.allCases) { unit in
                    Text(unit.title).tag(unit)
                }
            }
            .pickerStyle(.segmented)
            .disabled(!weather.isEnabled)
        } header: {
            Text("Weather")
        } footer: {
            Group {
                if let message {
                    Text(message).foregroundStyle(.red)
                } else if let place = weather.place {
                    if let conditions = weather.conditions {
                        Text("\(place.displayName): \(conditions.description), \(weather.formatted(conditions.temperature)).")
                    } else {
                        Text(place.displayName)
                    }
                } else {
                    Text("Weather from Open-Meteo. Only the city name you enter is sent; never your location.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func lookUp() {
        isSearching = true
        message = nil
        Task {
            message = await weather.setCity(city)
            isSearching = false
        }
    }
}

/// A System Settings-style thumbnail: a tiny window drawn in light, dark, or split.
private struct ThemeChoice: View {
    let theme: Appearance.Theme
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                thumbnail
                    .frame(width: 84, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: isSelected ? 3 : 1)
                    )
                Text(theme.title)
                    .font(.callout)
                    .fontWeight(isSelected ? .semibold : .regular)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PKPressStyle())
        .accessibilityLabel(theme.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var thumbnail: some View {
        switch theme {
        case .light:
            MiniWindow(dark: false)
        case .dark:
            MiniWindow(dark: true)
        case .system:
            HStack(spacing: 0) {
                MiniWindow(dark: false)
                    .frame(width: 42, alignment: .leading)
                    .clipped()
                MiniWindow(dark: true)
                    .frame(width: 42, alignment: .trailing)
                    .clipped()
            }
        }
    }
}

private struct MiniWindow: View {
    let dark: Bool

    var body: some View {
        let background = dark ? Color(white: 0.16) : Color(white: 0.93)
        let window = dark ? Color(white: 0.26) : Color.white
        let line = dark ? Color.white.opacity(0.25) : Color.black.opacity(0.12)

        ZStack(alignment: .topLeading) {
            background
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 2.5) {
                    Circle().fill(Color.red.opacity(0.85)).frame(width: 4, height: 4)
                    Circle().fill(Color.yellow.opacity(0.85)).frame(width: 4, height: 4)
                    Circle().fill(Color.green.opacity(0.85)).frame(width: 4, height: 4)
                }
                RoundedRectangle(cornerRadius: 1.5).fill(Color.accentColor).frame(width: 26, height: 4)
                RoundedRectangle(cornerRadius: 1.5).fill(line).frame(width: 40, height: 3)
                RoundedRectangle(cornerRadius: 1.5).fill(line).frame(width: 32, height: 3)
            }
            .padding(6)
            .frame(width: 64, height: 40, alignment: .topLeading)
            .background(window, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .padding(.leading, 10)
            .padding(.top, 10)
        }
        .frame(width: 84, height: 56)
    }
}

/// A few real tiles in the chosen layout, with Keep Awake shown switched on.
private struct LayoutPreview: View {
    private let appearance = Appearance.shared
    private let tools: [ToolID] = [.grabText, .keepAwake, .systemMonitor, .pinToScreen, .colorPicker]

    var body: some View {
        let layout = appearance.layout
        let shown = Array(tools.prefix(layout == .iconsOnly ? 5 : (layout == .compact ? 4 : 2)))
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: layout.columns)
        PKGlassGroup(spacing: 8) {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(shown) { tool in
                    ToolTile(tool: tool, isOn: tool == .keepAwake, subtitle: tool == .keepAwake && layout.showsTitles ? "42m left" : nil)
                }
            }
        }
        .frame(width: 292)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.thickMaterial))
    }
}

/// Everything pinned to the menu bar: show or hide each one's reading, or unpin it.
private struct MenuBarItemsSection: View {
    private let pins = MenuBarPins.shared

    var body: some View {
        Section {
            if pins.pinned.isEmpty {
                Text("Nothing is pinned yet. Use the pin button on a tab in the menu, or right-click the date or weather.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(pins.pinned) { pin in
                    HStack(spacing: 10) {
                        Text(pin.title)
                        Spacer()
                        if pin.hasValue {
                            Picker("", selection: Binding(
                                get: { pins.showsValue(pin) },
                                set: { pins.setShowsValue($0, for: pin) }
                            )) {
                                Text("Icon + value").tag(true)
                                Text("Icon only").tag(false)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 180)
                        }
                        Button {
                            pins.unpin(pin)
                        } label: {
                            Image(systemName: "pin.slash")
                        }
                        .buttonStyle(.borderless)
                        .help("Unpin \(pin.title)")
                    }
                }
            }
        } header: {
            Text("Menu Bar Items")
        } footer: {
            Text("You can also right-click a pinned item to change this. ⌘-drag items in the menu bar to reorder them.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
