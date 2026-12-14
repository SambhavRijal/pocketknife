import SwiftUI

/// A page in the Settings window. The app's own pages are listed below; every other page is
/// contributed by a module (`PocketknifeModule.settingsPanes`) and draws its own `content`.
public struct SettingsPane: Identifiable, Hashable {
    /// Stable id (e.g. "clipboard").
    public let id: String
    public let title: String
    /// One line under the page title, also matched by the sidebar search.
    public let subtitle: String
    /// `nil` = the Pocketknife knife from the asset catalog.
    public let symbol: String?
    public let color: Color
    public let section: SettingsSection
    /// Pages are sorted by this within their section.
    public let order: Double
    /// The page body; `nil` for the app's own pages, which `SettingsPage` draws itself.
    public let content: (@MainActor () -> AnyView)?

    /// One of the app's own pages.
    public init(id: String, title: String, subtitle: String, symbol: String?, color: Color,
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
    public init<Content: View>(id: String, title: String, subtitle: String, symbol: String?, color: Color,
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

    public static func == (lhs: SettingsPane, rhs: SettingsPane) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// The app's own pages plus every loaded module's pages.
    @MainActor
    public static var allCases: [SettingsPane] {
        SettingsSection.allCases.flatMap { $0.panes } + [.about]
    }

    public func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || title.localizedCaseInsensitiveContains(q) || subtitle.localizedCaseInsensitiveContains(q)
    }
}

// The app's own pages.
public extension SettingsPane {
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
    static let store = SettingsPane(
        id: "store", title: "Tool Store",
        subtitle: "Browse more tools and add them to Pocketknife.",
        symbol: "bag.fill", color: .blue, section: .app, order: 3)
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
public enum SettingsSection: CaseIterable, Identifiable, Sendable {
    case app, tools, utilities, privacy

    public var id: Self { self }

    public var title: String? {
        switch self {
        case .app: nil
        case .tools: "Tools"
        case .utilities: "Utilities"
        case .privacy: "Privacy"
        }
    }

    /// The app's own pages in this section, then the modules' pages, each sorted by `order`.
    @MainActor
    public var panes: [SettingsPane] {
        let own: [SettingsPane] = switch self {
        case .app: [.overview, .general, .appearance, .store]
        case .tools: [.tools]
        case .utilities: []
        case .privacy: [.permissions]
        }
        let fromModules = ModuleRegistry.shared.settingsPanes.filter { $0.section == self }
        return (own + fromModules).sorted { $0.order < $1.order }
    }
}
