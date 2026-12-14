import AppKit
import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

// Pocketknife's Settings window: its own layout rather than a System Settings clone.
// A sidebar with the brand, a search field and grouped pages (About pinned at the foot),
// and a page area with a large tinted header over the page's content.

// MARK: - Pages

/// A page in the Settings window. The app's own pages are listed below; every other page is
/// contributed by a module (`PocketknifeModule.settingsPanes`) and draws its own `content`.
struct SettingsPane: Identifiable, Hashable {
    /// Stable id (e.g. "clipboard").
    let id: String
    let title: String
    /// One line under the page title, also matched by the sidebar search.
    let subtitle: String
    /// `nil` = the Pocketknife knife from the asset catalog.
    let symbol: String?
    let color: Color
    let section: SettingsSection
    /// Pages are sorted by this within their section.
    let order: Double
    /// The page body; `nil` for the app's own pages, which `SettingsPage` draws itself.
    let content: (@MainActor () -> AnyView)?

    /// One of the app's own pages.
    init(id: String, title: String, subtitle: String, symbol: String?, color: Color,
         section: SettingsSection, order: Double = 0) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.color = color
        self.section = section
        self.order = order
        self.content = nil
    }

    /// A module's page.
    init<Content: View>(id: String, title: String, subtitle: String, symbol: String?, color: Color,
                        section: SettingsSection, order: Double = 1000,
                        @ViewBuilder content: @escaping @MainActor () -> Content) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.color = color
        self.section = section
        self.order = order
        self.content = { AnyView(content()) }
    }

    static func == (lhs: SettingsPane, rhs: SettingsPane) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// The app's own pages plus every loaded module's pages.
    @MainActor
    static var allCases: [SettingsPane] {
        SettingsSection.allCases.flatMap { $0.panes } + [.about]
    }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || title.localizedCaseInsensitiveContains(q) || subtitle.localizedCaseInsensitiveContains(q)
    }
}

// The app's own pages.
extension SettingsPane {
    static let overview = SettingsPane(
        id: "overview", title: "Overview",
        subtitle: "Everything at a glance, one click from anywhere.",
        symbol: nil, color: .orange, section: .app, order: 0)
    static let general = SettingsPane(
        id: "general", title: "General",
        subtitle: "Startup, the cleaning timer and saved Wi-Fi passwords.",
        symbol: "gearshape.fill", color: .gray, section: .app, order: 1)
    static let appearance = SettingsPane(
        id: "appearance", title: "Appearance",
        subtitle: "Theme, how tools are laid out, Nepali date and weather.",
        symbol: "paintpalette.fill", color: .indigo, section: .app, order: 2)
    static let tools = SettingsPane(
        id: "tools", title: "Tools & Shortcuts",
        subtitle: "Switch tools on or off and give each one a shortcut.",
        symbol: "square.grid.2x2.fill", color: .orange, section: .tools, order: 0)
    static let permissions = SettingsPane(
        id: "permissions", title: "Permissions",
        subtitle: "What Pocketknife can access, and which tools need it.",
        symbol: "hand.raised.fill", color: .red, section: .privacy, order: 0)
    /// Pinned at the sidebar's foot, so it isn't in any section's list.
    static let about = SettingsPane(
        id: "about", title: "About",
        subtitle: "Version and a little about Pocketknife.",
        symbol: "info.circle.fill", color: .cyan, section: .privacy, order: 1000)
}

/// How the sidebar groups the pages. About is pinned at the sidebar's foot instead.
enum SettingsSection: CaseIterable, Identifiable {
    case app, tools, utilities, privacy

    var id: Self { self }

    var title: String? {
        switch self {
        case .app: nil
        case .tools: "Tools"
        case .utilities: "Utilities"
        case .privacy: "Privacy"
        }
    }

    /// The app's own pages in this section, then the modules' pages, each sorted by `order`.
    @MainActor
    var panes: [SettingsPane] {
        let own: [SettingsPane] = switch self {
        case .app: [.overview, .general, .appearance]
        case .tools: [.tools]
        case .utilities: []
        case .privacy: [.permissions]
        }
        let fromModules = ModuleRegistry.shared.settingsPanes.filter { $0.section == self }
        return (own + fromModules).sorted { $0.order < $1.order }
    }
}

// MARK: - Window content

struct SettingsView: View {
    @Bindable private var router = SettingsRouter.shared
    @State private var query = ""

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(selection: $router.selection, query: $query)
                .frame(width: 232)
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 1)
            SettingsPage(pane: router.selection, selection: $router.selection)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 820, idealWidth: 900, minHeight: 560, idealHeight: 640)
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea() // runs under the transparent title bar
        .onAppear { Permissions.shared.refresh() }
    }
}

// MARK: - Sidebar

private struct SettingsSidebar: View {
    @Binding var selection: SettingsPane
    @Binding var query: String
    private let permissions = Permissions.shared
    private let updater = SelfUpdater.shared

    var body: some View {
        let missing = Permission.allCases.filter { permissions.status($0) != .granted }.count
        let hasUpdate = updater.availableRelease != nil

        VStack(alignment: .leading, spacing: 0) {
            // Brand
            HStack(spacing: 10) {
                PaneIcon(pane: .overview, size: 32)
                    .shadow(color: Color.orange.opacity(0.35), radius: 6, y: 2)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Pocketknife")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                    Text("Settings")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 46)
            .padding(.bottom, 16)

            SidebarSearchField(text: $query)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(SettingsSection.allCases) { section in
                        let panes = section.panes.filter { $0.matches(query) }
                        if !panes.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                if let title = section.title {
                                    Text(title.uppercased())
                                        .font(.system(size: 10, weight: .semibold))
                                        .tracking(0.7)
                                        .foregroundStyle(.tertiary)
                                        .padding(.leading, 10)
                                        .padding(.bottom, 3)
                                }
                                ForEach(panes) { pane in
                                    SidebarRow(pane: pane, isSelected: selection == pane,
                                               badge: pane == .permissions ? missing : 0) { choose(pane) }
                                }
                            }
                        }
                    }
                    if !SettingsPane.allCases.contains(where: { $0.matches(query) }) {
                        Text("No settings match “\(query)”.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
            .scrollIndicators(.never)

            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(height: 1)
            SidebarRow(
                pane: .about,
                isSelected: selection == .about,
                badge: hasUpdate ? 1 : 0,
                trailing: hasUpdate ? nil : Bundle.main.shortVersion
            ) {
                choose(.about)
            }
            .padding(10)
        }
        .background(Color.primary.opacity(0.035))
    }

    private func choose(_ pane: SettingsPane) {
        withAnimation(.easeOut(duration: 0.16)) { selection = pane }
    }
}

private struct SidebarSearchField: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Search settings", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($focused)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(focused ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}

private struct SidebarRow: View {
    let pane: SettingsPane
    let isSelected: Bool
    var badge: Int = 0
    var trailing: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                PaneIcon(pane: pane, size: 22)
                Text(pane.title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 10, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 17, minHeight: 17)
                        .background(Capsule().fill(Color.orange))
                } else if let trailing {
                    Text(trailing)
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(hovering ? 0.06 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.85))
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Page

private struct SettingsPage: View {
    let pane: SettingsPane
    @Binding var selection: SettingsPane

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(pane: pane)
            Group {
                if let content = pane.content {
                    content()
                } else {
                    switch pane {
                    case .overview: OverviewSettingsView(selection: $selection)
                    case .general: GeneralSettingsView()
                    case .appearance: AppearanceSettingsView()
                    case .tools: ToolsSettingsView()
                    case .permissions: PermissionsSettingsView()
                    case .about: AboutSettingsView()
                    default: EmptyView()
                    }
                }
            }
            // Pages built as grouped Forms sit straight on the page instead of a grey slab.
            .scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(alignment: .top) {
            LinearGradient(colors: [pane.color.opacity(0.16), pane.color.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 220)
                .allowsHitTesting(false)
        }
        .id(pane)
        .transition(.opacity)
    }
}

private struct PageHeader: View {
    let pane: SettingsPane

    var body: some View {
        HStack(spacing: 14) {
            PaneIcon(pane: pane, size: 44)
                .shadow(color: pane.color.opacity(0.4), radius: 9, y: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(pane.title)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text(pane.subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 30)
        .padding(.top, 40)
        .padding(.bottom, 16)
    }
}

// MARK: - Building blocks

/// White symbol on a rounded coloured square.
struct PaneIcon: View {
    let pane: SettingsPane
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(pane.color.gradient)
            Group {
                if let symbol = pane.symbol {
                    Image(systemName: symbol)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image("MenuBarIcon")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                }
            }
            .foregroundStyle(.white)
            .frame(width: size * 0.58, height: size * 0.58)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Same rounded-square style for tools and permissions in the lists.
private struct RowIcon: View {
    let symbol: String
    var color: Color = .accentColor
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(color.gradient)
            Image(systemName: symbol)
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A rounded card with an optional small title above and a footnote below.
private struct SettingsCard<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color.primary.opacity(scheme == .dark ? 0.05 : 0.035)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7))
            if let footer {
                Text(footer)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// Icon, title and detail on the left; a control on the right.
private struct SettingsRow<Accessory: View>: View {
    var symbol: String?
    var color: Color = .accentColor
    let title: String
    var detail: String?
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                RowIcon(symbol: symbol, color: color, size: 28)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

private struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.07))
            .frame(height: 0.7)
            .padding(.leading, 54)
    }
}

/// The scrolling body of a custom page, padded to line up with the header.
private struct PageScroll<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 22) {
                content
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 30)
            .padding(.top, 4)
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Overview

private struct OverviewSettingsView: View {
    @Binding var selection: SettingsPane
    private let settings = ToolSettings.shared
    private let permissions = Permissions.shared
    private let launchAtLogin = LaunchAtLogin.shared

    var body: some View {
        let enabled = ToolID.allCases.filter { settings.isEnabled($0) }.count
        let granted = Permission.allCases.filter { permissions.status($0) == .granted }.count
        let total = Permission.allCases.count

        PageScroll {
            HStack(spacing: 12) {
                StatTile(symbol: "square.grid.2x2.fill", color: .orange,
                         value: "\(enabled)", unit: "of \(ToolID.allCases.count)", label: "Tools switched on") {
                    go(.tools)
                }
                StatTile(symbol: granted == total ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
                         color: granted == total ? .green : .orange,
                         value: "\(granted)", unit: "of \(total)", label: "Permissions granted") {
                    go(.permissions)
                }
                StatTile(symbol: "power", color: launchAtLogin.isEnabled ? .green : .gray,
                         value: launchAtLogin.isEnabled ? "On" : "Off", unit: nil, label: "Launch at login") {
                    launchAtLogin.setEnabled(!launchAtLogin.isEnabled)
                }
            }

            SettingsCard(title: "Jump to") {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(SettingsPane.allCases.filter { $0 != .overview && $0 != .about }) { pane in
                        PaneShortcut(pane: pane) { go(pane) }
                    }
                }
                .padding(8)
            }
        }
        .onAppear { launchAtLogin.refresh() }
    }

    private func go(_ pane: SettingsPane) {
        withAnimation(.easeOut(duration: 0.16)) { selection = pane }
    }
}

private struct StatTile: View {
    let symbol: String
    let color: Color
    let value: String
    let unit: String?
    let label: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(color)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(color.opacity(0.15)))
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .opacity(hovering ? 1 : 0)
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(value)
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        if let unit {
                            Text(unit)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(label)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color.primary.opacity(hovering ? 0.07 : (scheme == .dark ? 0.05 : 0.035))))
            .overlay(shape.strokeBorder(hovering ? color.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 0.8))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct PaneShortcut: View {
    let pane: SettingsPane
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                PaneIcon(pane: pane, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(pane.title)
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(pane.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.06 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - General

private struct GeneralSettingsView: View {
    private let launchAtLogin = LaunchAtLogin.shared
    private let settings = ToolSettings.shared

    var body: some View {
        PageScroll {
            SettingsCard(title: "Startup",
                         footer: "Works most reliably when Pocketknife is in your Applications folder.") {
                SettingsRow(symbol: "power", color: .green, title: "Launch at login",
                            detail: "Start Pocketknife quietly in the menu bar when you log in.") {
                    Toggle("", isOn: Binding(
                        get: { launchAtLogin.isEnabled },
                        set: { launchAtLogin.setEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                if launchAtLogin.needsApproval {
                    RowDivider()
                    SettingsRow(symbol: "exclamationmark.triangle.fill", color: .orange, title: "Needs approval",
                                detail: "macOS wants you to allow Pocketknife in Login Items.") {
                        Button("Open Login Items") { launchAtLogin.openLoginItemsSettings() }
                    }
                }
                if let error = launchAtLogin.lastError {
                    RowDivider()
                    Text(error)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                }
            }

            SettingsCard(title: "Cleaning",
                         footer: "Clean Keyboard and Clean Screen always unlock the keyboard when this timer ends.") {
                SettingsRow(symbol: "keyboard", color: .mint, title: "Keyboard lock timer",
                            detail: "How long the keyboard stays locked while you wipe it.") {
                    Picker("", selection: Binding(
                        get: { settings.cleaningSeconds },
                        set: { settings.cleaningSeconds = $0 }
                    )) {
                        Text("30 s").tag(30)
                        Text("1 min").tag(60)
                        Text("2 min").tag(120)
                        Text("3 min").tag(180)
                        Text("5 min").tag(300)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 250)
                }
            }

            SettingsCard(title: "Wi-Fi",
                         footer: "After the first read, Pocketknife keeps a copy in your login keychain so Wi-Fi Password doesn't ask for your admin password every time.") {
                SettingsRow(symbol: "key.fill", color: .blue, title: "Saved Wi-Fi passwords",
                            detail: "Forget them and Wi-Fi Password will ask macOS again.") {
                    Button("Forget All", role: .destructive) {
                        let count = WiFiPasswordCache.removeAll()
                        Toast.shared.show(
                            "Forgot saved Wi-Fi passwords",
                            message: count == 0 ? "None were saved." : "Wi-Fi Password will ask macOS again next time.",
                            symbol: "key.slash"
                        )
                    }
                }
            }
        }
        .onAppear { launchAtLogin.refresh() }
    }
}

// MARK: - Tools

private enum ToolFilter: String, CaseIterable, Identifiable {
    case all = "All", on = "On", off = "Off"
    var id: Self { self }
}

private struct ToolsSettingsView: View {
    private let settings = ToolSettings.shared
    @State private var filter: ToolFilter = .all

    var body: some View {
        let enabled = ToolID.allCases.filter { settings.isEnabled($0) }.count

        PageScroll {
            HStack(spacing: 12) {
                Picker("Show", selection: $filter) {
                    ForEach(ToolFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 180)
                Spacer()
                Text("\(enabled) of \(ToolID.allCases.count) on")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }

            ForEach(ToolGroup.allCases) { group in
                let all = ToolID.tools(in: group)
                let shown = all.filter(passes)
                if !shown.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ToolGroupHeader(group: group, tools: all, settings: settings)
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                                  alignment: .leading, spacing: 12) {
                            ForEach(shown) { tool in
                                ToolCard(tool: tool, settings: settings)
                            }
                        }
                    }
                }
            }

            if ToolID.allCases.filter(passes).isEmpty {
                Text(filter == .on ? "No tools are switched on." : "Every tool is switched on.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
    }

    private func passes(_ tool: ToolID) -> Bool {
        switch filter {
        case .all: true
        case .on: settings.isEnabled(tool)
        case .off: !settings.isEnabled(tool)
        }
    }
}

private struct ToolGroupHeader: View {
    let group: ToolGroup
    let tools: [ToolID]
    let settings: ToolSettings

    var body: some View {
        let allOn = tools.allSatisfy { settings.isEnabled($0) }
        HStack(spacing: 7) {
            Image(systemName: group.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(group.rawValue)
                .font(.system(size: 14, weight: .bold, design: .rounded))
            Spacer()
            Button(allOn ? "Turn All Off" : "Turn All On") {
                for tool in tools { settings.setEnabled(tool, !allOn) }
            }
            .buttonStyle(.link)
            .font(.system(size: 11.5))
        }
        .padding(.horizontal, 2)
    }
}

private struct ToolCard: View {
    let tool: ToolID
    let settings: ToolSettings
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let enabled = settings.isEnabled(tool)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                RowIcon(symbol: tool.symbol, color: enabled ? tool.tint : .gray, size: 32)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { settings.isEnabled(tool) },
                    set: { settings.setEnabled(tool, $0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(tool.title)
                    .font(.system(size: 13, weight: .semibold))
                Text(tool.summary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Image(systemName: "keyboard")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                KeyboardShortcuts.Recorder(for: .tool(tool))
                    .disabled(!enabled)
                Spacer(minLength: 0)
            }
            .opacity(enabled ? 1 : 0.45)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 156, alignment: .topLeading)
        .background(shape.fill(Color.primary.opacity(scheme == .dark ? 0.05 : 0.035)))
        .overlay(shape.strokeBorder(enabled ? tool.tint.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 0.8))
        .animation(.easeOut(duration: 0.15), value: enabled)
    }
}

// MARK: - Scroll Reverser

/// Settings ▸ Scroll Reverser (contributed by `ScrollReverserModule`).
struct ScrollingSettingsView: View {
    var body: some View {
        PageScroll {
            ScrollReverserPanel()
                .frame(maxWidth: 440, alignment: .leading)
            Text("Each mouse and trackpad shows up the first time it scrolls while Scroll Reverser is on. Open a device's details to rename it, set its sideways direction, or forget it. A Magic Mouse scrolls smoothly, like a trackpad.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440, alignment: .leading)
        }
    }
}

// MARK: - Permissions

private struct PermissionsSettingsView: View {
    private let permissions = Permissions.shared

    var body: some View {
        let granted = Permission.allCases.filter { permissions.status($0) == .granted }.count
        let total = Permission.allCases.count
        let all = Permission.allCases

        PageScroll {
            SettingsCard {
                HStack(spacing: 16) {
                    ZStack {
                        Circle()
                            .stroke(Color.primary.opacity(0.1), lineWidth: 6)
                        Circle()
                            .trim(from: 0, to: total == 0 ? 0 : CGFloat(granted) / CGFloat(total))
                            .stroke(granted == total ? Color.green.gradient : Color.orange.gradient,
                                    style: StrokeStyle(lineWidth: 6, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(granted)/\(total)")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                    .frame(width: 58, height: 58)
                    .animation(.easeOut(duration: 0.3), value: granted)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(granted == total ? "Everything's granted" : "\(total - granted) still to grant")
                            .font(.system(size: 15, weight: .semibold))
                        Text("Pocketknife only asks when a tool that needs a permission is used. You can grant them ahead of time here.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
            }

            SettingsCard(title: "Access") {
                ForEach(Array(all.enumerated()), id: \.element) { index, permission in
                    if index > 0 { RowDivider() }
                    PermissionRow(permission: permission, permissions: permissions)
                }
            }
        }
        .task {
            // Screen Recording and Accessibility don't notify on change, so poll while visible.
            while !Task.isCancelled {
                permissions.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

private struct PermissionRow: View {
    let permission: Permission
    let permissions: Permissions

    var body: some View {
        let status = permissions.status(permission)
        HStack(alignment: .top, spacing: 12) {
            RowIcon(symbol: permission.symbol, color: status == .granted ? .green : (status == .denied ? .gray : .orange), size: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(permission.title)
                        .font(.system(size: 13, weight: .medium))
                    StatusBadge(status: status)
                }
                Text(permission.explanation)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Used by " + permission.usedBy.map(\.title).joined(separator: ", "))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            if status != .granted {
                Button(status == .notDetermined ? "Grant…" : "Open Settings") {
                    Task { await permissions.request(permission) }
                }
                .controlSize(.small)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.green)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

private struct StatusBadge: View {
    let status: PermissionStatus

    var body: some View {
        let color: Color = switch status {
        case .granted: .green
        case .notDetermined: .orange
        case .denied: .secondary
        }
        Text(status.label)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

// MARK: - About

private struct AboutSettingsView: View {
    private let updater = SelfUpdater.shared

    var body: some View {
        let enabled = ToolID.allCases.filter { ToolSettings.shared.isEnabled($0) }.count

        PageScroll {
            SettingsCard {
                VStack(spacing: 12) {
                    PaneIcon(pane: .overview, size: 88)
                        .shadow(color: Color.orange.opacity(0.4), radius: 14, y: 5)
                        .padding(.top, 8)
                    Text("Pocketknife")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                    Text("Version \(Bundle.main.versionString)")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                    Text("Small Mac tools that live in your menu bar: capture, Wi-Fi, cleaning, power and system.")
                        .font(.system(size: 12.5))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 380)
                    HStack(spacing: 28) {
                        stat("\(ToolID.allCases.count)", "tools")
                        stat("\(enabled)", "switched on")
                        stat("\(ToolGroup.allCases.count)", "groups")
                    }
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                }
                .frame(maxWidth: .infinity)
                .padding(16)
            }

            SettingsCard(
                title: "Updates",
                footer: "Checks GitHub Releases for new versions and shows release notes before upgrading."
            ) {
                SettingsRow(
                    symbol: updater.availableRelease != nil ? "arrow.down.circle.fill" : "arrow.triangle.2.circlepath",
                    color: updater.availableRelease != nil ? .green : .cyan,
                    title: updateTitle,
                    detail: updateDetail
                ) {
                    if updater.state == .checking {
                        ProgressView().controlSize(.small)
                    } else if updater.availableRelease != nil {
                        Button("View Update…") {
                            UpdateWindowController.shared.show()
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Check for Updates") {
                            Task { await updater.check(userInitiated: true) }
                        }
                    }
                }
                RowDivider()
                SettingsRow(
                    symbol: "clock.arrow.circlepath",
                    color: .blue,
                    title: "Check automatically",
                    detail: "Check for new releases once a day in the background."
                ) {
                    Toggle("", isOn: Binding(
                        get: { updater.automaticallyChecks },
                        set: { updater.automaticallyChecks = $0 }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }
        }
    }

    private var updateTitle: String {
        if let release = updater.availableRelease {
            return "Pocketknife \(release.version) is available"
        }
        switch updater.state {
        case .checking: return "Checking for updates…"
        case .upToDate: return "You’re up to date"
        case .failed: return "Couldn’t check for updates"
        default: return "Software updates"
        }
    }

    private var updateDetail: String {
        if let release = updater.availableRelease {
            return "Click View Update to read release notes and upgrade."
        }
        if case .failed(let message) = updater.state {
            return message
        }
        if let last = updater.lastChecked {
            return "Last checked \(last.formatted(date: .abbreviated, time: .shortened))."
        }
        return "Current version \(updater.currentVersion)."
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }
}

private extension Bundle {
    var versionString: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    var shortVersion: String {
        "v" + (infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
    }
}
