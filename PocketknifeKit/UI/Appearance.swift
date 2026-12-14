import AppKit
import Observation
import SwiftUI

/// Look and feel. Like macOS's own apps and most menu bar apps, Pocketknife has no private
/// colour themes: accent colour, Liquid Glass and transparency come from System Settings ▸
/// Appearance. The only choices here are light/dark (for people who want the menu to differ
/// from the system) and how the tools are laid out.
@Observable
@MainActor
public final class Appearance {
    public static let shared = Appearance()

    public enum Theme: String, CaseIterable, Identifiable {
        case system
        case light
        case dark

        public var id: String { rawValue }

        /// Same wording as System Settings ▸ Appearance.
        public var title: String {
            switch self {
            case .system: "Auto"
            case .light: "Light"
            case .dark: "Dark"
            }
        }
    }

    public enum Layout: String, CaseIterable, Identifiable {
        case comfortable
        case compact
        case iconsOnly

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .comfortable: "Comfortable"
            case .compact: "Compact"
            case .iconsOnly: "Icons Only"
            }
        }

        public var detail: String {
            switch self {
            case .comfortable: "One tool per row, with a short description."
            case .compact: "2 tools per row, icon beside the name."
            case .iconsOnly: "5 tools per row. Hover over an icon to see its name."
            }
        }

        public var columns: Int {
            switch self {
            case .comfortable: 1
            case .compact: 2
            case .iconsOnly: 5
            }
        }

        public var tileHeight: CGFloat {
            switch self {
            case .comfortable: 46
            case .compact: 42
            case .iconsOnly: 48
            }
        }

        public var showsTitles: Bool { self != .iconsOnly }
    }

    public var theme: Theme {
        didSet {
            UserDefaults.standard.set(theme.rawValue, forKey: Keys.theme)
            applyTheme()
        }
    }

    public var layout: Layout {
        didSet { UserDefaults.standard.set(layout.rawValue, forKey: Keys.layout) }
    }

    public enum DateScript: String, CaseIterable, Identifiable {
        case nepali
        case english

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .nepali: "नेपाली"
            case .english: "English"
            }
        }
    }

    /// Shows today's Bikram Sambat date at the top of the menu.
    public var showsNepaliDate: Bool {
        didSet { UserDefaults.standard.set(showsNepaliDate, forKey: Keys.showsNepaliDate) }
    }

    public var nepaliDateScript: DateScript {
        didSet { UserDefaults.standard.set(nepaliDateScript.rawValue, forKey: Keys.nepaliDateScript) }
    }

    public static let nepaliDateSizeRange: ClosedRange<Double> = 11...20
    public static let defaultNepaliDateSize: Double = 14

    /// Point size of the date in the menu header.
    public var nepaliDateSize: Double {
        didSet { UserDefaults.standard.set(nepaliDateSize, forKey: Keys.nepaliDateSize) }
    }

    private enum Keys {
        static let theme = "appearance.theme"
        static let layout = "appearance.layout"
        static let showsNepaliDate = "appearance.showsNepaliDate"
        static let nepaliDateScript = "appearance.nepaliDateScript"
        static let nepaliDateSize = "appearance.nepaliDateSize"
    }

    /// Liquid Glass exists on macOS 26 (Tahoe) and later; older macOS gets the classic flat look.
    public static var supportsGlass: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    public var usesGlass: Bool { Self.supportsGlass }

    /// Always the accent colour chosen in System Settings ▸ Appearance.
    public var accentColor: Color { .accentColor }

    private init() {
        let defaults = UserDefaults.standard
        theme = Theme(rawValue: defaults.string(forKey: Keys.theme) ?? "") ?? .system
        layout = Layout(rawValue: defaults.string(forKey: Keys.layout) ?? "") ?? .comfortable
        showsNepaliDate = defaults.object(forKey: Keys.showsNepaliDate) as? Bool ?? true
        nepaliDateScript = DateScript(rawValue: defaults.string(forKey: Keys.nepaliDateScript) ?? "") ?? .nepali
        let savedSize = defaults.double(forKey: Keys.nepaliDateSize)
        nepaliDateSize = Self.nepaliDateSizeRange.contains(savedSize) ? savedSize : Self.defaultNepaliDateSize
        // Clean up settings from the earlier theme system.
        for key in ["appearance.style", "appearance.accent", "appearance.menuBackground"] {
            defaults.removeObject(forKey: key)
        }
    }

    /// Forces light or dark for every Pocketknife window (popover, settings, toasts), or follows macOS.
    public func applyTheme() {
        switch theme {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    public static let systemAppearanceSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Appearance-Settings.extension")!
}
