import AppKit
import Observation
import SwiftUI
import PocketknifeKit

/// Something that can live in the menu bar as its own item, next to the Pocketknife icon,
/// like the separate readouts in the Stats app.
enum MenuBarPin: String, CaseIterable, Identifiable {
    case cpu, memory, network, storage, temperature, battery, weather, nepaliDate, keepAwake
    // Whole sections of the menu: clicking the item opens that section on its own.
    case capture, wifi, clean, power, utilities, display, audio, toggles
    /// Just the per-app volume mixer.
    case mixer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .network: "Network"
        case .storage: "Storage"
        case .temperature: "Temperature"
        case .battery: "Battery"
        case .weather: "Weather"
        case .nepaliDate: "Nepali Date"
        case .keepAwake: "Keep Awake"
        case .mixer: "App Volume"
        default: tab?.title ?? rawValue.capitalized
        }
    }

    /// The menu section this pin opens, for the section pins.
    var tab: MenuTab? {
        switch self {
        case .capture: .capture
        case .wifi: .wifi
        case .clean: .clean
        case .power: .power
        case .utilities: .utilities
        case .display: .display
        case .audio: .audio
        case .toggles: .toggles
        default: nil
        }
    }

    /// The stat card shown when the item is clicked, if it has one.
    var stat: StatKind? {
        switch self {
        case .cpu: .cpu
        case .memory: .memory
        case .network: .network
        case .storage: .storage
        case .temperature: .temperature
        case .battery: .battery
        default: nil
        }
    }

    /// Pins that show a reading next to their icon, which can be switched to icon only.
    var hasValue: Bool {
        switch self {
        case .cpu, .memory, .network, .storage, .temperature, .battery, .weather, .keepAwake, .display, .audio: true
        default: false
        }
    }

    /// Pins whose text changes on its own, so they need the refresh timer. Section pins and
    /// App Volume never change and cost nothing while pinned.
    var refreshesPeriodically: Bool {
        switch self {
        case .cpu, .memory, .network, .storage, .temperature, .battery, .weather, .nepaliDate, .keepAwake, .display, .audio: true
        default: false
        }
    }

    /// Pins that need SystemMonitor readings.
    var usesSystemMonitor: Bool {
        switch self {
        case .cpu, .memory, .network, .storage, .temperature: true
        default: false
        }
    }

    /// The pin for a tool tile, if that tool can be pinned.
    init?(tool: ToolID) {
        switch tool {
        case .keepAwake: self = .keepAwake
        case .systemMonitor: self = .cpu
        case .batteryHealth: self = .battery
        default: return nil
        }
    }

    init?(tab: MenuTab) {
        switch tab {
        case .cpu: self = .cpu
        case .memory: self = .memory
        case .network: self = .network
        case .storage: self = .storage
        case .temperature: self = .temperature
        case .battery: self = .battery
        case .capture: self = .capture
        case .wifi: self = .wifi
        case .clean: self = .clean
        case .power: self = .power
        case .utilities: self = .utilities
        case .display: self = .display
        case .audio: self = .audio
        case .toggles: self = .toggles
        default: return nil
        }
    }
}

/// Owns one `NSStatusItem` per pinned thing and keeps their text fresh.
///
/// New status items appear to the left of existing ones, so pins sit next to the Pocketknife
/// icon. ⌘-drag moves them; the position is remembered per pin. Readings are refreshed every
/// 2 s, without the `ps` calls, and only while at least one stat is pinned.
@Observable
@MainActor
final class MenuBarPins {
    static let shared = MenuBarPins()

    /// Pinned items, in the order they were pinned.
    private(set) var pinned: [MenuBarPin]

    @ObservationIgnored private var items: [MenuBarPin: NSStatusItem] = [:]
    @ObservationIgnored private var handlers: [MenuBarPin: PinClickHandler] = [:]
    @ObservationIgnored private var popover: NSPopover?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var tick = 0
    /// Menu bar images by symbol name; drawn once, reused on every refresh.
    @ObservationIgnored private var imageCache: [String: NSImage] = [:]
    /// What each item currently shows, so unchanged items aren't touched.
    @ObservationIgnored private var shown: [MenuBarPin: String] = [:]

    /// Pins shown as just their icon, without the reading next to it.
    private(set) var iconOnly: Set<MenuBarPin>

    private static let key = "menuBar.pins"
    private static let iconOnlyKey = "menuBar.pins.iconOnly"

    private init() {
        pinned = (UserDefaults.standard.stringArray(forKey: Self.key) ?? []).compactMap(MenuBarPin.init(rawValue:))
        iconOnly = Set((UserDefaults.standard.stringArray(forKey: Self.iconOnlyKey) ?? []).compactMap(MenuBarPin.init(rawValue:)))
    }

    /// Whether the pin shows its reading (CPU %, temperature, …) next to the icon.
    func showsValue(_ pin: MenuBarPin) -> Bool {
        pin.hasValue && !iconOnly.contains(pin)
    }

    func setShowsValue(_ show: Bool, for pin: MenuBarPin) {
        if show { iconOnly.remove(pin) } else { iconOnly.insert(pin) }
        UserDefaults.standard.set(iconOnly.map(\.rawValue), forKey: Self.iconOnlyKey)
        refresh()
    }

    // MARK: Public

    /// Creates the pinned items. Call once at launch.
    func start() {
        for pin in pinned {
            Self.startServices(for: pin)
            makeItem(for: pin)
        }
        updateTimer()
        refresh()
    }

    func isPinned(_ pin: MenuBarPin) -> Bool { pinned.contains(pin) }

    func toggle(_ pin: MenuBarPin) {
        isPinned(pin) ? unpin(pin) : self.pin(pin)
    }

    func pin(_ pin: MenuBarPin) {
        guard !isPinned(pin) else { return }
        pinned.append(pin)
        save()
        Self.startServices(for: pin)
        makeItem(for: pin)
        updateTimer()
        refresh()
    }

    func unpin(_ pin: MenuBarPin) {
        if let popover, popover.isShown { popover.performClose(nil) }
        popover = nil
        pinned.removeAll { $0 == pin }
        shown[pin] = nil
        save()
        if let item = items.removeValue(forKey: pin) {
            NSStatusBar.system.removeStatusItem(item)
        }
        handlers[pin] = nil
        updateTimer()
    }

    /// Readings some pins need running in the background (all of these are idempotent).
    private static func startServices(for pin: MenuBarPin) {
        switch pin {
        case .display: BrightnessController.shared.start()
        case .audio: AudioDeviceManager.shared.start()
        case .mixer:
            AudioDeviceManager.shared.start()
            AppVolumeMixer.shared.start()
        default: break
        }
    }

    // MARK: Items

    private func makeItem(for pin: MenuBarPin) {
        guard items[pin] == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "pocketknife.pin.\(pin.rawValue)"
        if let button = item.button {
            let handler = PinClickHandler(pin: pin)
            handlers[pin] = handler
            button.target = handler
            button.action = #selector(PinClickHandler.clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .medium)
            button.toolTip = "\(pin.title) · Pocketknife"
        }
        items[pin] = item
    }

    fileprivate func clicked(_ pin: MenuBarPin, button: NSStatusBarButton) {
        let isRightClick = NSApp.currentEvent?.type == .rightMouseUp
            || NSApp.currentEvent?.modifierFlags.contains(.control) == true
        if isRightClick {
            // The feature's full panel with all its options, plus Unpin.
            showPopover(PinDetailView(pin: pin), from: button)
            return
        }
        switch pin {
        case .keepAwake:
            KeepAwake.shared.toggle()
            refresh()
        case .nepaliDate:
            showPopover(NepaliCalendarView(), from: button)
        case .weather:
            showPopover(WeatherPinCard(), from: button)
        default:
            showPopover(MenuBarPinPanel(pin: pin), from: button)
        }
    }

    private func showPopover<Content: View>(_ content: Content, from button: NSStatusBarButton) {
        if let popover, popover.isShown {
            popover.performClose(nil)
            self.popover = nil
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(
            rootView: content
                .frame(width: 308)
                .padding(12)
                .pkAccent()
        )
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        self.popover = popover
    }

    // MARK: Refreshing

    private func updateTimer() {
        timer?.invalidate()
        timer = nil
        guard pinned.contains(where: \.refreshesPeriodically) else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { _ in
            Task { @MainActor in MenuBarPins.shared.refreshTick() }
        }
        // Lets macOS batch this wake-up with others.
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func refreshTick() {
        tick += 1
        Task {
            // Only what's pinned, at the pace it changes: temperature every 4 s, disk space every minute.
            var parts: SystemMonitor.Parts = []
            if isPinned(.cpu) { parts.insert(.cpu) }
            if isPinned(.memory) { parts.insert(.memory) }
            if isPinned(.network) { parts.insert(.network) }
            if isPinned(.temperature), tick % 2 == 1 { parts.insert(.temperature) }
            if isPinned(.storage), tick % 30 == 1 { parts.insert(.storage) }
            let monitor = SystemMonitor.shared
            let due = monitor.stale(parts, olderThan: 1.5) // an open card may have just read them
            if !due.isEmpty {
                await monitor.sample(due)
            }
            if isPinned(.battery), tick % 5 == 1 {
                BatteryMonitor.shared.sample()
            }
            if isPinned(.weather), tick % 150 == 1 {
                WeatherService.shared.refreshIfStale()
            }
            if isPinned(.display), tick % 2 == 1 {
                BrightnessController.shared.start() // re-reads Apple panels' levels
            }
            refresh()
        }
    }

    private func refresh() {
        for (pin, item) in items {
            guard let button = item.button else { continue }
            var content = Self.content(for: pin)
            if content.symbol != nil && iconOnly.contains(pin) { content.text = "" }
            let key = (content.symbol ?? "") + "|" + content.text
            if shown[pin] == key { continue } // nothing changed: leave the item alone
            shown[pin] = key
            if let symbol = content.symbol {
                button.image = image(symbol, description: pin.title)
                button.imageScaling = .scaleNone
            } else {
                button.image = nil
            }
            // Icon-only items (Keep Awake while off) must not keep a text slot, or the image is
            // pushed off-centre.
            button.imagePosition = content.text.isEmpty ? .imageOnly : .imageLeading
            button.title = content.text.isEmpty ? "" : (content.symbol == nil ? content.text : " " + content.text)
            button.setAccessibilityLabel("\(pin.title) \(content.text)")
        }
    }

    private static func content(for pin: MenuBarPin) -> (symbol: String?, text: String) {
        let monitor = SystemMonitor.shared
        switch pin {
        case .cpu:
            return ("cpu", monitor.cpu.map { StatFormat.percent($0.total) } ?? "–")
        case .memory:
            return ("memorychip", monitor.memory.map { StatFormat.percent($0.fraction) } ?? "–")
        case .network:
            return ("arrow.up.arrow.down", "↓\(compactRate(monitor.networkDown)) ↑\(compactRate(monitor.networkUp))")
        case .storage:
            return ("internaldrive", monitor.storage.map { StatFormat.file(Double($0.available)) } ?? "–")
        case .temperature:
            return ("thermometer.medium", monitor.temperatures?.cpu.map { "\(Int($0.rounded()))°" }
                ?? SystemMonitor.thermalTitle(monitor.thermalState))
        case .battery:
            guard let info = BatteryMonitor.shared.info else { return ("battery.100", "–") }
            let percent = info.chargePercent ?? 0
            let symbol: String
            if info.isCharging || info.isPluggedIn {
                symbol = "battery.100percent.bolt"
            } else {
                symbol = percent > 87 ? "battery.100percent" : percent > 62 ? "battery.75percent"
                    : percent > 37 ? "battery.50percent" : percent > 12 ? "battery.25percent" : "battery.0percent"
            }
            return (symbol, "\(percent)%")
        case .weather:
            let weather = WeatherService.shared
            guard let conditions = weather.conditions else { return ("cloud", "–°") }
            return (conditions.symbol, weather.formatted(conditions.temperature))
        case .nepaliDate:
            return (nil, nepaliDateText(full: false) ?? "")
        case .keepAwake:
            let keepAwake = KeepAwake.shared
            return keepAwake.isActive
                ? ("KeepAwakeCupFill", keepAwake.shortRemainingText)
                : ("KeepAwakeCup", "")
        case .display:
            let displays = BrightnessController.shared.displays
            guard let display = displays.first(where: \.isBuiltIn) ?? displays.first else { return ("sun.max", "") }
            return (display.level < 0.01 ? "sun.min" : "sun.max", "\(Int((display.level * 100).rounded()))%")
        case .audio:
            guard let volume = AudioDeviceManager.shared.volume(for: .output) else { return ("speaker.wave.2", "") }
            if volume.isMuted { return ("speaker.slash", "") }
            return ("speaker.wave.2", "\(Int((volume.level * 100).rounded()))%")
        case .mixer:
            return ("slider.vertical.3", "")
        default:
            return (pin.tab?.symbol ?? "square.grid.2x2", "")
        }
    }

    private func image(_ symbol: String, description: String) -> NSImage? {
        if let cached = imageCache[symbol] { return cached }
        let made = Self.menuBarImage(symbol, description: description)
        imageCache[symbol] = made
        return made
    }

    /// A symbol drawn centred on a fixed 18 pt-tall template canvas, the size other menu bar
    /// icons use. Drawing it ourselves stops AppKit from cropping symbols whose artwork sits
    /// below the baseline (the cup's saucer) and keeps every pin the same height.
    private static func menuBarImage(_ symbol: String, description: String) -> NSImage? {
        // Pocketknife's own icons (the Keep Awake cup) come from the asset catalog; the rest are SF Symbols.
        guard let base = NSImage(named: symbol)
            ?? NSImage(systemSymbolName: symbol, accessibilityDescription: description)?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        else { return nil }
        let canvasHeight: CGFloat = 19
        let scale = min(1, canvasHeight / max(base.size.height, 1))
        // Whole-point sizes and origins keep the artwork on the pixel grid; fractional ones
        // blur every edge.
        let drawn = NSSize(width: (base.size.width * scale).rounded(), height: (base.size.height * scale).rounded())
        let canvas = NSSize(width: drawn.width, height: canvasHeight)
        let image = NSImage(size: canvas, flipped: false) { rect in
            let origin = NSPoint(x: ((rect.width - drawn.width) / 2).rounded(), y: ((rect.height - drawn.height) / 2).rounded())
            base.draw(in: NSRect(origin: origin, size: drawn))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }

    /// "↓1.2M" style: one decimal below 10, no unit suffix "B/s" to stay narrow.
    private static func compactRate(_ bytesPerSecond: Double) -> String {
        let units = ["B", "K", "M", "G"]
        var value = max(0, bytesPerSecond)
        var unit = 0
        while value >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        return value < 10 && unit > 0 ? String(format: "%.1f%@", value, units[unit]) : "\(Int(value))\(units[unit])"
    }

    /// "३ मंसिर" in the bar, "बुधबार, ३ मंसिर २०८३" when copied (or the English versions).
    static func nepaliDateText(full: Bool) -> String? {
        guard let date = NepaliDate() else { return nil }
        let nepali = Appearance.shared.nepaliDateScript == .nepali
        if full {
            return nepali ? "\(date.weekdayNameNepali), \(date.nepaliString)" : "\(date.weekdayName), \(date.englishString)"
        }
        return nepali ? "\(NepaliDate.devanagari(date.day)) \(date.monthNameNepali)" : "\(date.day) \(date.monthName)"
    }

    private func save() {
        UserDefaults.standard.set(pinned.map(\.rawValue), forKey: Self.key)
    }
}

/// Target/action receiver for one pinned item (NSStatusBarButton needs an NSObject target).
@MainActor
private final class PinClickHandler: NSObject {
    let pin: MenuBarPin

    init(pin: MenuBarPin) {
        self.pin = pin
    }

    @objc func clicked(_ sender: NSStatusBarButton) {
        MenuBarPins.shared.clicked(pin, button: sender)
    }

}

/// The weather card shown from a pinned weather item.
private struct WeatherPinCard: View {
    private let weather = WeatherService.shared

    var body: some View {
        PKCard {
            PKCardSection(weather.place?.displayName ?? weather.cityQuery) {
                if let conditions = weather.conditions {
                    HStack(spacing: 12) {
                        Image(systemName: conditions.symbol)
                            .weatherSymbolStyle()
                            .font(.system(size: 30))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(weather.formatted(conditions.temperature))
                                .font(.system(size: 26, weight: .semibold))
                                .monospacedDigit()
                            Text(conditions.description)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                    VStack(spacing: 4) {
                        PKDetailRow(title: "Feels like", value: weather.formatted(conditions.feelsLike))
                        PKDetailRow(title: "High / Low", value: "\(weather.formatted(conditions.high)) / \(weather.formatted(conditions.low))")
                        PKDetailRow(title: "Humidity", value: "\(conditions.humidity)%")
                        PKDetailRow(title: "Wind", value: "\(Int(conditions.windSpeed.rounded())) \(weather.windUnit)")
                    }
                } else {
                    Text("Loading weather…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { weather.refreshIfStale() }
    }
}

/// Pin / unpin button used in tab headers and next to pinnable things.
struct PinToMenuBarButton: View {
    let pin: MenuBarPin
    private let pins = MenuBarPins.shared

    var body: some View {
        let isPinned = pins.isPinned(pin)
        Button {
            pins.toggle(pin)
        } label: {
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(isPinned ? Color.accentColor : Color.secondary)
                .frame(width: 20, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(PKPressStyle())
        .help(isPinned ? "Remove \(pin.title) from the menu bar" : "Pin \(pin.title) to the menu bar")
        .accessibilityLabel(isPinned ? "Unpin \(pin.title) from the menu bar" : "Pin \(pin.title) to the menu bar")
    }
}

/// What a pinned item shows on right-click: the feature's own panel with all its options,
/// then a button to remove it from the menu bar.
private struct PinDetailView: View {
    let pin: MenuBarPin

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content
            if pin.hasValue {
                Toggle("Show value next to the icon", isOn: Binding(
                    get: { MenuBarPins.shared.showsValue(pin) },
                    set: { MenuBarPins.shared.setShowsValue($0, for: pin) }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 11))
                .padding(.horizontal, 4)
            }
            Button {
                MenuBarPins.shared.unpin(pin)
            } label: {
                Label("Unpin from Menu Bar", systemImage: "pin.slash")
                    .font(.system(size: 11, weight: .medium))
                    .frame(maxWidth: .infinity, minHeight: 26)
                    .panelCard(cornerRadius: 7)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PKPressStyle())
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch pin {
        case .keepAwake:
            KeepAwakePanel()
        case .weather:
            WeatherPinCard()
        case .nepaliDate:
            NepaliCalendarView()
        default:
            MenuBarPinPanel(pin: pin)
        }
    }
}

/// What a stat or section pin opens: the stat card, the app mixer, or the whole section.
private struct MenuBarPinPanel: View {
    let pin: MenuBarPin

    var body: some View {
        if let stat = pin.stat {
            StatTabView(kind: stat)
        } else if pin == .mixer {
            AppMixerCard()
                .onAppear {
                    AudioDeviceManager.shared.start()
                    AppVolumeMixer.shared.start()
                }
        } else if let tab = pin.tab {
            VStack(alignment: .leading, spacing: 8) {
                Text(tab.title)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .padding(.horizontal, 2)
                MenuTabPanel(tab: tab)
            }
        }
    }
}

/// Today's date in both scripts and the A.D. date, with copy buttons.
private struct NepaliDatePinCard: View {
    var body: some View {
        PKCard {
            PKCardSection("Today") {
                if let date = NepaliDate() {
                    row("\(date.weekdayNameNepali), \(date.nepaliString)")
                    row("\(date.weekdayName), \(date.englishString) B.S.")
                    row(Date.now.formatted(date: .complete, time: .omitted))
                }
            }
        }
    }

    private func row(_ text: String) -> some View {
        HStack {
            Text(text).font(.system(size: 12.5, weight: .medium))
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                Toast.shared.show("Copied", message: text, symbol: "calendar")
            } label: {
                Image(systemName: "doc.on.doc").font(.system(size: 10.5))
            }
            .buttonStyle(.borderless)
            .help("Copy")
        }
    }
}

/// Small pin shown on the top-left of anything that's pinned to the menu bar.
struct PinnedBadge: View {
    var size: CGFloat = 8

    var body: some View {
        Image(systemName: "pin.fill")
            .font(.system(size: size, weight: .bold))
            .rotationEffect(.degrees(45))
            .foregroundStyle(Color.accentColor)
            .accessibilityLabel("Pinned to menu bar")
    }
}
