import AppKit
import SwiftUI
import PocketknifeKit

// The frame around the tools: a vertical side rail (tabs, then Settings / Quit at its foot)
// and, beside it, a header with the Nepali date and weather over the selected tab's content.

// MARK: - Header

/// Nepali date on the left, weather on the right.
struct MenuPanelHeader: View {
    private let appearance = Appearance.shared
    private let weather = WeatherService.shared

    var body: some View {
        HStack(spacing: 8) {
            if appearance.showsNepaliDate {
                NepaliDateLabel().offset(x: -4)
            } else {
                Text("Pocketknife")
                    .font(.system(size: 13, weight: .semibold))
            }

            Spacer(minLength: 6)

            if weather.isEnabled {
                WeatherChip().offset(x: 2)
            }
        }
        .frame(height: 36)
    }
}

/// Today's Bikram Sambat date, e.g. "मंगलबार, १ मंसिर २०८३". Hover for the English and A.D.
/// dates; click to copy. Refreshes every minute so it rolls over at midnight while open.
struct NepaliDateLabel: View {
    private let appearance = Appearance.shared
    @State private var hovering = false
    @State private var showingCalendar = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if let date = NepaliDate(context.date) {
                let nepali = appearance.nepaliDateScript == .nepali
                let weekday = nepali ? date.weekdayNameNepali : date.weekdayName
                let text = nepali ? date.nepaliString : date.englishString

                Button {
                    showingCalendar.toggle()
                } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(weekday)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(text)
                            .font(.system(size: appearance.nepaliDateSize + 1.5, weight: .semibold))
                            .monospacedDigit()
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(hovering ? 0.07 : 0))
                    )
                }
                .buttonStyle(PKPressStyle())
                .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
                .overlay(alignment: .topLeading) {
                    if MenuBarPins.shared.isPinned(.nepaliDate) { PinnedBadge(size: 7).offset(x: -2, y: -2) }
                }
                .popover(isPresented: $showingCalendar, arrowEdge: .bottom) {
                    NepaliCalendarView()
                }
                .contextMenu {
                    Button("Copy Date") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        Toast.shared.show("Copied", message: text, symbol: "calendar")
                    }
                    Button(MenuBarPins.shared.isPinned(.nepaliDate) ? "Unpin from Menu Bar" : "Pin to Menu Bar") {
                        MenuBarPins.shared.toggle(.nepaliDate)
                    }
                }
                .help("\(date.weekdayName), \(date.englishString) B.S.\n\(context.date.formatted(date: .long, time: .omitted))\nClick for the calendar · right-click to copy")
            }
        }
    }
}

/// "☀️ 24°" — click for details (feels like, high/low, humidity, wind).
struct WeatherChip: View {
    private let weather = WeatherService.shared
    @State private var hovering = false
    @State private var showingDetails = false

    var body: some View {
        Button {
            showingDetails.toggle()
        } label: {
            HStack(spacing: 5) {
                if let conditions = weather.conditions {
                    Image(systemName: conditions.symbol)
                        .weatherSymbolStyle()
                        .font(.system(size: 15))
                    Text(weather.formatted(conditions.temperature))
                        .font(.system(size: 17, weight: .light))
                        .monospacedDigit()
                } else if weather.status == .loading {
                    ProgressView().controlSize(.mini)
                    Text("—°").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.secondary)
                } else {
                    Image(systemName: "icloud.slash")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.07 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(PKPressStyle())
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        .help(helpText)
        .accessibilityLabel(helpText)
        .overlay(alignment: .topLeading) {
            if MenuBarPins.shared.isPinned(.weather) { PinnedBadge(size: 7).offset(x: -3, y: -3) }
        }
        .popover(isPresented: $showingDetails, arrowEdge: .bottom) {
            WeatherDetails()
        }
        .contextMenu {
            Button(MenuBarPins.shared.isPinned(.weather) ? "Unpin from Menu Bar" : "Pin to Menu Bar") {
                MenuBarPins.shared.toggle(.weather)
            }
        }
        .onAppear { weather.refreshIfStale() }
    }

    private var helpText: String {
        guard let conditions = weather.conditions else {
            if case .failed(let message) = weather.status { return message }
            return "Loading weather…"
        }
        let place = weather.place?.name ?? weather.cityQuery
        return "\(conditions.description), \(weather.formatted(conditions.temperature)) in \(place)"
    }
}

private struct WeatherDetails: View {
    private let weather = WeatherService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let conditions = weather.conditions {
                HStack(spacing: 10) {
                    Image(systemName: conditions.symbol)
                        .weatherSymbolStyle()
                        .font(.system(size: 30))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(weather.formatted(conditions.temperature))
                            .font(.system(size: 26, weight: .semibold))
                            .monospacedDigit()
                        Text(conditions.description)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    row("Feels like", weather.formatted(conditions.feelsLike))
                    row("High / Low", "\(weather.formatted(conditions.high)) / \(weather.formatted(conditions.low))")
                    row("Humidity", "\(conditions.humidity)%")
                    row("Wind", "\(Int(conditions.windSpeed.rounded())) \(weather.windUnit)")
                }
                .font(.system(size: 11.5))

                Divider()

                HStack {
                    Label(weather.place?.displayName ?? weather.cityQuery, systemImage: "location")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(conditions.fetchedAt, style: .relative)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    Button {
                        weather.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .disabled(weather.status == .loading)
                    .help("Refresh")
                }
            } else {
                switch weather.status {
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                    Button("Try Again") { weather.refresh() }
                default:
                    ProgressView("Loading weather…").controlSize(.small)
                }
            }

            Text("Change the city in Settings ▸ Appearance.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(width: 240)
    }

    @ViewBuilder
    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }
}

extension View {
    /// Weather symbols in their own colours. In light mode their white clouds can't be seen on
    /// the menu, so there they take the text colour.
    func weatherSymbolStyle() -> some View { modifier(WeatherSymbolStyle()) }
}

private struct WeatherSymbolStyle: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if scheme == .dark {
            content.symbolRenderingMode(.multicolor)
        } else {
            content.symbolRenderingMode(.hierarchical).foregroundStyle(.primary)
        }
    }
}

// MARK: - Tabs

/// Every tab in the popover: the tool groups, then the live stats.
enum MenuTab: String, CaseIterable, Identifiable {
    case capture, wifi, clean, power, system
    case utilities, display, audio, toggles
    case cpu, memory, network, storage, temperature, battery

    var id: String { rawValue }

    var group: ToolGroup? {
        switch self {
        case .capture: .capture
        case .wifi: .wifi
        case .clean: .clean
        case .power: .power
        case .system: .system
        default: nil
        }
    }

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

    var title: String {
        if let group { return group.rawValue }
        switch self {
        case .utilities: return "Utilities"
        case .display: return "Display"
        case .audio: return "Audio"
        case .toggles: return "Toggles"
        case .cpu: return "CPU"
        case .memory: return "Memory"
        case .network: return "Network"
        case .storage: return "Storage"
        case .battery: return "Battery"
        default: return "Temperature"
        }
    }

    var symbol: String {
        if let group { return group.symbol }
        switch self {
        case .utilities: return "wrench.and.screwdriver"
        case .display: return "sun.max"
        case .audio: return "speaker.wave.2"
        case .toggles: return "switch.2"
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .network: return "network"
        case .storage: return "internaldrive"
        case .battery: return "battery.75percent"
        default: return "thermometer.medium"
        }
    }

    var activeSymbol: String {
        if let group { return group.activeSymbol }
        switch self {
        case .utilities: return "wrench.and.screwdriver.fill"
        case .display: return "sun.max.fill"
        case .audio: return "speaker.wave.2.fill"
        case .cpu: return "cpu.fill"
        case .memory: return "memorychip.fill"
        case .storage: return "internaldrive.fill"
        default: return symbol
        }
    }

    @MainActor
    var hasActiveTool: Bool { group?.hasActiveTool ?? false }
}

/// The vertical rail down the panel's left edge: tool tabs on top, live stats below a fold
/// (the chevron hides or shows them), and Settings / Quit pinned at the bottom.
/// The selected tab gets a soft pill behind its icon and an accent notch on the rail's edge.
struct MenuSideRail: View {
    /// The tabs to draw (stat tabs are left out while the stats are folded away).
    let tabs: [MenuTab]
    @Binding var selection: MenuTab
    /// Any stat tab is enabled, so the fold has something to show or hide.
    let hasStatTabs: Bool
    let isStatsExpanded: Bool
    let onToggleStats: () -> Void
    /// How much taller the rail is than it needs to be.
    let onSlackChange: (CGFloat) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var indicator

    /// How far the stat tabs are unfolded, 0…1. Stepped by hand (see `animateReveal`) rather than
    /// with a SwiftUI animation: the MenuBarExtra window jumps straight to its final size and
    /// skips animated layout, so each frame has to be a real state change to grow the window too.
    @State private var statsReveal: CGFloat?
    @State private var stepper = SpringStepper()
    @AppStorage("store.visited") private var storeVisited = false

    private var storeHelp: String {
        let updates = ToolStore.shared.updateCount
        if updates > 0 { return "Tool Store · \(updates) update\(updates == 1 ? "" : "s")" }
        return storeVisited ? "Tool Store" : "Tool Store · get more tools"
    }

    var body: some View {
        let toolTabs = tabs.filter { $0.stat == nil }
        let statTabs = tabs.filter { $0.stat != nil }

        VStack(spacing: 2) {
            ForEach(toolTabs) { tab in
                RailTabButton(tab: tab, isActive: selection == tab, namespace: indicator) { choose(tab) }
            }

            if hasStatTabs {
                RailStatsFold(isExpanded: isStatsExpanded, action: onToggleStats)
                    .padding(.vertical, 3)
                if !statTabs.isEmpty {
                    // Always in the tree; the reveal animates its real height frame by frame,
                    // so the menu window grows and shrinks with it instead of jumping.
                    VStack(spacing: 2) {
                        ForEach(statTabs) { tab in
                            RailTabButton(tab: tab, isActive: selection == tab, namespace: indicator) { choose(tab) }
                        }
                    }
                    .modifier(RailReveal(
                        progress: statsReveal ?? (isStatsExpanded ? 1 : 0),
                        fullHeight: CGFloat(statTabs.count) * RailTabButton.height + CGFloat(statTabs.count - 1) * 2,
                        scales: !reduceMotion
                    ))
                    .allowsHitTesting(isStatsExpanded)
                    .accessibilityHidden(!isStatsExpanded)
                }
            }

            Spacer(minLength: 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height - 12 } action: { onSlackChange($0) }

            // The Tool Store, always visible so people find it. A dot until it's first opened,
            // and while tool updates are waiting.
            RailIconButton(symbol: "bag", help: storeHelp,
                           showsDot: !storeVisited || ToolStore.shared.updateCount > 0) {
                MenuBarPopover.dismiss()
                SettingsWindowController.shared.show(pane: .store)
            }

            RailIconButton(symbol: "gearshape", help: "Settings (⌘,)") {
                MenuBarPopover.dismiss()
                SettingsWindowController.shared.show()
            }
            .keyboardShortcut(",")

            RailIconButton(symbol: "power", help: "Quit Pocketknife (⌘Q)") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding(.vertical, 10)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.primary.opacity(scheme == .dark ? 0.05 : 0.035))
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(PanelChrome.border(scheme))
                .frame(width: 0.7)
        }
        .onChange(of: isStatsExpanded) { _, expanded in
            animateReveal(to: expanded ? 1 : 0)
        }
        .onAppear {
            if !stepper.isRunning { setReveal(isStatsExpanded ? 1 : 0) }
        }
        .onDisappear {
            stepper.stop()
            setReveal(isStatsExpanded ? 1 : 0)
        }
    }

    /// Unfolds or folds the stat tabs, one real layout pass per screen refresh.
    private func animateReveal(to target: CGFloat) {
        stepper.run(from: statsReveal ?? (1 - target), to: target, step: setReveal)
    }

    /// Sets the reveal with animations off, so no SwiftUI animation fights the manual steps.
    private func setReveal(_ value: CGFloat) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { statsReveal = value }
    }

    private func choose(_ tab: MenuTab) {
        withAnimation(PKMotion.shift) { selection = tab }
    }
}

/// Unfolds the stat tabs: lays them out at `fullHeight × progress`, clipped from the top,
/// fading and settling in. `progress` is stepped by `MenuSideRail.animateReveal`.
private struct RailReveal: ViewModifier {
    var progress: CGFloat
    let fullHeight: CGFloat
    let scales: Bool

    func body(content: Content) -> some View {
        let p = min(max(progress, 0), 1)
        content
            .frame(height: fullHeight, alignment: .top)
            .scaleEffect(scales ? 0.9 + 0.1 * p : 1, anchor: .top)
            .opacity(Double(min(1, p * 1.3)))
            .frame(height: fullHeight * p, alignment: .top)
            .clipped()
    }
}

private struct RailTabButton: View {
    static let height: CGFloat = 30

    let tab: MenuTab
    let isActive: Bool
    let namespace: Namespace.ID
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Button(action: action) {
            Image(systemName: isActive ? tab.activeSymbol : tab.symbol)
                .font(.system(size: 13.5, weight: isActive ? .semibold : .regular))
                .frame(width: 32, height: Self.height)
                .background {
                    if isActive {
                        shape.fill(PanelChrome.activeFill(scheme))
                            .matchedGeometryEffect(id: "pill", in: namespace)
                    } else if hovering {
                        shape.fill(Color.primary.opacity(0.07))
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let pin = MenuBarPin(tab: tab), MenuBarPins.shared.isPinned(pin) {
                        PinnedBadge(size: 7).padding(2)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if tab.hasActiveTool {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 5, height: 5)
                            .padding(3)
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(PKPressStyle())
        .foregroundStyle(isActive ? Color.accentColor : (hovering ? Color.primary : Color.secondary))
        .frame(maxWidth: .infinity)
        .overlay(alignment: .leading) {
            if isActive {
                UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0,
                                       bottomTrailingRadius: 2, topTrailingRadius: 2, style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: 3, height: 16)
                    .matchedGeometryEffect(id: "notch", in: namespace)
            }
        }
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        .help(tab.title)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// A short hairline with a chevron in the middle, between the tool tabs and the stat tabs.
private struct RailStatsFold: View {
    let isExpanded: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Rectangle().fill(PanelChrome.border(scheme)).frame(width: 7, height: 0.7)
                Image(systemName: reduceMotion && isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(isExpanded && !reduceMotion ? 180 : 0))
                Rectangle().fill(PanelChrome.border(scheme)).frame(width: 7, height: 0.7)
            }
            .frame(width: 32, height: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(PKPressStyle())
        .foregroundStyle(hovering ? Color.primary : Color.secondary.opacity(0.7))
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        .help(isExpanded ? "Hide stats" : "Show stats")
        .accessibilityLabel("Stats tabs")
        .accessibilityValue(isExpanded ? "Shown" : "Hidden")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Shows or hides CPU, memory, network, storage, temperature and battery")
    }
}

/// Tool Store, Settings and Quit at the foot of the rail.
private struct RailIconButton: View {
    let symbol: String
    let help: String
    /// Colours the icon (the store's bag); nil = plain grey like Settings and Quit.
    var tint: Color? = nil
    /// A small badge dot on the icon's corner.
    var showsDot = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: 32, height: 28)
                .background(
                    Circle()
                        .fill((tint ?? Color.primary).opacity(hovering ? (tint == nil ? 0.09 : 0.16) : 0))
                        .frame(width: 28, height: 28)
                )
                .overlay(alignment: .topTrailing) {
                    if showsDot {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 5, height: 5)
                            .offset(x: -8, y: 5)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PKPressStyle())
        .foregroundStyle(tint.map { hovering ? $0 : $0.opacity(0.85) } ?? (hovering ? Color.primary : Color.secondary))
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        .help(help)
        .accessibilityLabel(help)
    }
}

extension ToolGroup {
    var symbol: String {
        switch self {
        case .capture: "camera.viewfinder"
        case .wifi: "wifi"
        case .clean: "sparkles"
        case .power: "bolt"
        case .system: "macbook"
        }
    }

    var activeSymbol: String {
        switch self {
        case .power: "bolt.fill"
        default: symbol
        }
    }

    /// A toggle in this group is on (e.g. Keep Awake), so its tab shows a dot.
    @MainActor
    var hasActiveTool: Bool {
        ToolID.tools(in: self).contains { $0.isToggle && AppState.shared.isActive($0) }
    }
}
