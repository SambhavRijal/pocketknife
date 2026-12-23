import AppKit
import SwiftUI
import PocketknifeKit

/// The menu bar popover: a vertical rail of tabs on the left (Settings / Quit at its foot) and,
/// beside it, the header (Nepali date + weather) over the selected tab. Chrome lives in MenuPanelChrome.swift.
struct MenuContentView: View {
    private let settings = ToolSettings.shared
    private let appearance = Appearance.shared
    private let state = AppState.shared

    @AppStorage("menu.selectedTab") private var selectedTabRaw = MenuTab.capture.rawValue
    /// Whether the stats row (CPU, memory, …) is shown under the tool tabs. Persists across launches.
    @AppStorage("menu.statsExpanded") private var statsExpanded = true
    /// The last non-stat tab picked, so collapsing the stats row has somewhere to land.
    @AppStorage("menu.lastToolTab") private var lastToolTab = MenuTab.capture.rawValue
    /// The stats row was opened just for this popover session (a hotkey asked for a stat tab
    /// while it was collapsed). Never persisted; cleared when the popover closes.
    @State private var statsPeek = false

    /// Height given to the tab's content. Springs to the content's own height, so the menu grows
    /// and shrinks smoothly from tab to tab.
    @State private var contentHeight: CGFloat = 200
    /// The content's own height, as last measured.
    @State private var measuredHeight: CGFloat?
    @State private var stepper = SpringStepper()
    @State private var railSlack = RailSlack()

    private static let railWidth: CGFloat = 46
    private static let contentWidth: CGFloat = 300
    private static let padding: CGFloat = 12
    /// The header, the gap under it and the padding.
    private static let heightAroundTab: CGFloat = 36 + 10 + padding * 2
    private static var panelWidth: CGFloat { railWidth + contentWidth + padding * 2 }
    private var innerWidth: CGFloat { Self.contentWidth }

    /// Leave room for the header, section title and menu bar so the popover never runs off-screen.
    private var maxContentHeight: CGFloat {
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 800
        return max(200, screenHeight - 140)
    }

    /// Tool groups with at least one tool switched on, then the stat tabs (shown while
    /// System Monitor / Battery Health are enabled).
    private var visibleTabs: [MenuTab] {
        MenuTab.allCases.filter { tab in
            // The System group's two tools (System Monitor, Battery Health) now live as stat tabs.
            if tab == .system { return false }
            if let group = tab.group { return !settings.enabledTools(in: group).isEmpty }
            if tab == .battery { return settings.isEnabled(.batteryHealth) }
            if tab.stat != nil { return settings.isEnabled(.systemMonitor) }
            return true // Utilities, Display, Audio, Toggles are always shown
        }
    }

    /// The stats row is showing, either by the saved choice or for a peek.
    private var showsStats: Bool { statsExpanded || statsPeek }

    /// The tabs actually drawn: `visibleTabs`, minus the stat tabs while the stats row is collapsed.
    private var shownTabs: [MenuTab] {
        let tabs = visibleTabs
        return showsStats ? tabs : tabs.filter { $0.stat == nil }
    }

    /// Not the wide kind macOS uses with a mouse connected: it takes its own space, which pushed
    /// the cards sideways and cut them off. The wheel still scrolls.
    private var showsScrollBar: Bool {
        (measuredHeight ?? 0) > maxContentHeight && NSScroller.preferredScrollerStyle == .overlay
    }

    private var selection: Binding<MenuTab> {
        Binding(
            get: {
                let shown = shownTabs
                let saved = MenuTab(rawValue: selectedTabRaw) ?? .capture
                if shown.contains(saved) { return saved }
                // A stat tab saved while its row is collapsed: show the last tool tab instead,
                // without overwriting the saved choice.
                if saved.stat != nil, let last = MenuTab(rawValue: lastToolTab), shown.contains(last) {
                    return last
                }
                return shown.first ?? .capture
            },
            set: { setSelectedTab($0) }
        )
    }

    private var statsAnimation: Animation { PKMotion.shift }

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: appearance.layout.columns)
        let tabs = visibleTabs

        HStack(alignment: .top, spacing: 0) {
            MenuSideRail(
                tabs: tabs, // stat tabs stay in so the rail can animate them in and out
                selection: selection,
                hasStatTabs: tabs.contains { $0.stat != nil },
                isStatsExpanded: showsStats,
                onToggleStats: toggleStats,
                onSlackChange: { railSlack.value = $0 }
            )
            .frame(width: Self.railWidth)

            VStack(alignment: .leading, spacing: 10) {
                MenuPanelHeader()

                if tabs.isEmpty {
                    Text("All tools are turned off. Enable some in Settings.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 80)
                } else {
                    // A ZStack, so the old tab fades out under the new one instead of above it.
                    ZStack(alignment: .top) {
                        ScrollView(.vertical) {
                            tabContent(selection.wrappedValue, columns: columns)
                                .frame(width: innerWidth)
                                // Rounded + thresholded so sub-point jitter can't ping-pong the frame, and
                                // applied on the next run-loop turn so the MenuBarExtra window isn't resized
                                // from inside its own layout pass ("already being laid out" loop).
                                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { height in
                                    guard abs(height - (measuredHeight ?? 0)) >= 1 else { return }
                                    DispatchQueue.main.async { fit(to: height) }
                                }
                        }
                        // No scroll bar flashing while the menu is only growing to fit.
                        .scrollIndicators(showsScrollBar ? .automatic : .never)
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(width: innerWidth, height: min(measuredHeight ?? contentHeight, maxContentHeight))
                        .id(selection.wrappedValue) // fresh scroll position per tab
                        .transition(PKMotion.swapTransition)
                    }
                    // Only this height springs. The tab is full size from the start and the window's
                    // edge uncovers it, so nothing is cut off in the middle of the menu.
                    .frame(width: innerWidth, height: min(contentHeight, maxContentHeight), alignment: .top)
                }
            }
            .padding(Self.padding)
            .frame(width: Self.contentWidth + Self.padding * 2, alignment: .topLeading)
        }
        // The rail stretches to the content's height (and the content to the rail's, if taller).
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: Self.panelWidth)
        .background { menuBackdrop.ignoresSafeArea() }
        .pkAccent()
        // Jump to the tab whose card or panel just opened (also when triggered by a hotkey).
        .onChange(of: state.requestedTab) { _, requested in
            guard let requested, let tab = MenuTab(rawValue: requested) else { return }
            // A stat tab asked for while the stats row is collapsed: open it just for this session.
            if tab.stat != nil && !showsStats && visibleTabs.contains(tab) {
                withAnimation(statsAnimation) { statsPeek = true }
            }
            select(tab)
            state.requestedTab = nil
        }
        .onChange(of: KeepAwake.shared.isActive) { _, active in if active { select(.power) } }
        .onAppear { WeatherService.shared.refreshIfStale() }
        .onDisappear { statsPeek = false }
    }

    /// A frosted layer like Control Center's, so windows behind the menu blur into colour
    /// instead of readable text. macOS makes it fully solid when Reduce Transparency is on.
    private var menuBackdrop: some View {
        Rectangle().fill(.thickMaterial)
    }

    private func select(_ tab: MenuTab) {
        guard visibleTabs.contains(tab) else { return }
        withAnimation(PKMotion.shift) { setSelectedTab(tab) }
    }

    /// Springs the menu to its content's height, or sets it straight away while the menu is closed.
    private func fit(to height: CGFloat) {
        guard abs(height - (measuredHeight ?? 0)) >= 1 else { return }
        let isFirst = measuredHeight == nil
        measuredHeight = height
        let limit = maxContentHeight
        guard MenuBarController.shared.isShown, !isFirst else {
            stepper.stop()
            contentHeight = height
            return
        }
        let goal = min(height, limit)
        // The menu never gets shorter than its rail. Springing to that height, not to one it can't
        // reach, lets it settle softly instead of stopping dead.
        let floor = (MenuBarController.shared.contentHeight ?? 0) - railSlack.value - Self.heightAroundTab
        stepper.run(from: max(min(contentHeight, limit), floor), to: max(goal, floor)) {
            contentHeight = $0
        } done: {
            contentHeight = height // not cut to this screen: the next one may be taller
        }
    }

    /// Saves the selection, remembering tool (non-stat) tabs as the fallback for a collapsed stats row.
    private func setSelectedTab(_ tab: MenuTab) {
        selectedTabRaw = tab.rawValue
        if tab.stat == nil { lastToolTab = tab.rawValue }
    }

    /// The chevron: during a peek it just closes the peek (the saved choice stays collapsed);
    /// otherwise it flips the saved choice. Collapsing off a stat tab lands on the last tool tab.
    private func toggleStats() {
        withAnimation(statsAnimation) {
            if statsPeek {
                statsPeek = false
            } else {
                statsExpanded.toggle()
            }
            if !showsStats, let current = MenuTab(rawValue: selectedTabRaw), current.stat != nil {
                let tools = visibleTabs.filter { $0.stat == nil }
                let last = MenuTab(rawValue: lastToolTab)
                if let fallback = tools.first(where: { $0 == last }) ?? tools.first {
                    setSelectedTab(fallback)
                }
            }
        }
    }

    /// The selected tab's title, then its tool grid (and any open panels) or its stats card.
    private func tabContent(_ tab: MenuTab, columns: [GridItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(tab.title)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                Spacer()
                if let pin = MenuBarPin(tab: tab) {
                    PinToMenuBarButton(pin: pin)
                }
                Button {
                    MenuBarPopover.dismiss()
                    SettingsWindowController.shared.show()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PKPressStyle())
                .help("Choose which tools show here")
            }
            .padding(.horizontal, 2)
            .padding(.bottom, 2)
            MenuTabPanel(tab: tab)
        }
        .padding(.vertical, 2) // keeps glass edges from being clipped by the scroll view
    }
}

/// The rail's spare height. A plain class: it changes on every step of the spring, and nothing
/// needs redrawing for it.
private final class RailSlack {
    var value: CGFloat = 0
}

/// A tab's own content (tool grid and its extras, a stat card, or a feature panel), without
/// the title row. Used in the popover and by section pins in the menu bar.
struct MenuTabPanel: View {
    let tab: MenuTab
    private let settings = ToolSettings.shared
    private let appearance = Appearance.shared

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: appearance.layout.columns)
        VStack(alignment: .leading, spacing: 8) {
            if let group = tab.group {
                PKGlassGroup(spacing: 8) {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(settings.enabledTools(in: group)) { tool in
                            ToolButton(tool: tool)
                        }
                    }
                }
                GroupAccessories(group: group, settings: settings)
            } else if let stat = tab.stat {
                StatTabView(kind: stat)
            } else {
                switch tab {
                case .utilities: UtilitiesView()
                case .display: BrightnessPanel()
                case .audio: AudioPanel()
                case .toggles: QuickTogglesPanel()
                default: EmptyView()
                }
            }
        }
    }
}

/// Extra content under a group's grid: recent colors, the Keep Awake panel, the battery card.
/// Renders nothing (and takes no space) when there's nothing to show.
private struct GroupAccessories: View {
    let group: ToolGroup
    let settings: ToolSettings

    var body: some View {
        let showColors = group == .capture && settings.isEnabled(.colorPicker) && !ColorPickerTool.shared.history.isEmpty
        let showKeepAwake = group == .power && settings.isEnabled(.keepAwake) && KeepAwake.shared.isActive
        let pinCount = group == .capture ? PinManager.shared.count : 0
        let showLidAwake = group == .power && LidAwake.shared.isActive

        if showColors || showKeepAwake || showLidAwake || pinCount > 0 {
            VStack(spacing: 8) {
                if pinCount > 0 { PinnedBar(count: pinCount) }
                if showColors { RecentColorsView() }
                if showLidAwake { LidAwakePanel() }
                if showKeepAwake { KeepAwakePanel() }
            }
            .padding(.top, 2)
        }
    }
}

/// "3 pinned images · Close All" while Pin to Screen pins are open.
private struct PinnedBar: View {
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "pin.fill")
                .foregroundStyle(.tint)
            Text(count == 1 ? "1 pinned image" : "\(count) pinned images")
            Spacer()
            Button("Close All") { PinManager.shared.closeAll() }
                .buttonStyle(.borderless)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .pkSurface(cornerRadius: 12, panel: true)
    }
}

private struct ToolButton: View {
    let tool: ToolID

    private let state = AppState.shared
    @State private var isHovering = false

    var body: some View {
        let isOn = tool.isToggle && state.isActive(tool)

        Button {
            ToolRunner.shared.run(tool, from: .menu)
        } label: {
            ToolTile(
                tool: tool,
                isOn: isOn,
                isHighlighted: isHovering,
                subtitle: tool == .keepAwake && isOn ? KeepAwake.shared.shortRemainingText : nil
            )
        }
        .buttonStyle(PKPressStyle())
        .onHover { inside in withAnimation(PKMotion.hover) { isHovering = inside } }
        .contextMenu {
            if tool == .keepAwake {
                KeepAwakeContextMenu()
            }
        }
        .help(Appearance.shared.layout.showsTitles ? tool.summary : "\(tool.title): \(tool.summary)")
        .accessibilityLabel(tool.title)
        .accessibilityValue(tool.isToggle ? (isOn ? "On" : "Off") : "")
    }
}

/// How a tool looks in the grid. Shared by the popover and the Appearance preview in Settings.
/// Comfortable: one wide row per tool with its description. Compact: two per row, icon beside
/// the name. Icons Only: a row of rounded-square icons.
struct ToolTile: View {
    let tool: ToolID
    var isOn = false
    var isHighlighted = false
    var subtitle: String?

    private let appearance = Appearance.shared

    var body: some View {
        let layout = appearance.layout

        Group {
            switch layout {
            case .comfortable: wideRow
            case .compact: compactRow
            case .iconsOnly: iconBadge(size: 32, symbolSize: 14)
                    .frame(maxWidth: .infinity, minHeight: layout.tileHeight)
            }
        }
        .overlay(alignment: .topLeading) {
            // Drawn inside the tile (not as an overlay on the glass) so it always shows.
            if let pin = MenuBarPin(tool: tool), MenuBarPins.shared.isPinned(pin) {
                PinnedBadge(size: 9).padding(.leading, 5).padding(.top, 5)
            }
        }
        .contentShape(Rectangle())
        .pkSurface(cornerRadius: 12, highlighted: isHighlighted)
    }

    /// Icon, name and a one-line description, with a state pill or a chevron at the end.
    private var wideRow: some View {
        HStack(spacing: 10) {
            iconBadge(size: 30, symbolSize: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(tool.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle ?? tool.summary)
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            trailingMark
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, minHeight: appearance.layout.tileHeight, alignment: .leading)
    }

    /// Icon beside the name; the subtitle (e.g. Keep Awake's time left) under it.
    private var compactRow: some View {
        HStack(spacing: 8) {
            iconBadge(size: 26, symbolSize: 12.5)
            VStack(alignment: .leading, spacing: 0) {
                Text(tool.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: appearance.layout.tileHeight, alignment: .leading)
    }

    /// A rounded square in the tool's colour: a light wash when idle, filled while switched on.
    private func iconBadge(size: CGFloat, symbolSize: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
        return ZStack {
            shape.fill(isOn ? AnyShapeStyle(tool.tint.gradient) : AnyShapeStyle(tool.tint.opacity(0.15)))
            tool.iconImage(isOn: isOn)
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(isOn ? Color.white : tool.tint)
        }
        .frame(width: size, height: size)
    }

    /// "ON" for a running toggle, a faint chevron for everything else.
    @ViewBuilder
    private var trailingMark: some View {
        if tool.isToggle && isOn {
            Text("ON")
                .font(.system(size: 9, weight: .bold))
                .tracking(0.4)
                .foregroundStyle(tool.tint)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(tool.tint.opacity(0.15), in: Capsule())
        } else {
            Image(systemName: tool.isToggle ? "circle" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
    }
}

extension ToolID {
    /// The tile icon: Pocketknife's own cup for Keep Awake (SF Symbols only has a mug or a cup
    /// on a saucer), an SF Symbol for everything else.
    func iconImage(isOn: Bool) -> Image {
        if self == .keepAwake {
            return Image(isOn ? "KeepAwakeCupFill" : "KeepAwakeCup").renderingMode(.template)
        }
        return Image(systemName: isOn ? activeSymbol : symbol)
    }
}
