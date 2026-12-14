import AppKit
import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

/// Every way Window Layout can arrange a window.
enum WindowLayout: String, CaseIterable, Identifiable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds
    case maximize, almostMaximize, center, restore
    case previousDisplay, nextDisplay, larger, smaller

    var id: String { rawValue }

    /// How the layouts are grouped in the panel and in Settings.
    enum Category: String, CaseIterable, Identifiable {
        case halves = "Halves"
        case quarters = "Quarters"
        case thirds = "Thirds"
        case sizing = "Size & Position"

        var id: String { rawValue }

        var layouts: [WindowLayout] {
            WindowLayout.allCases.filter { $0.category == self }
        }

        var color: Color {
            switch self {
            case .halves: .blue
            case .quarters: .purple
            case .thirds: .teal
            case .sizing: .orange
            }
        }
    }

    var category: Category {
        switch self {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf: .halves
        case .topLeft, .topRight, .bottomLeft, .bottomRight: .quarters
        case .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds: .thirds
        default: .sizing
        }
    }

    var title: String {
        switch self {
        case .leftHalf: "Left Half"
        case .rightHalf: "Right Half"
        case .topHalf: "Top Half"
        case .bottomHalf: "Bottom Half"
        case .topLeft: "Top Left Quarter"
        case .topRight: "Top Right Quarter"
        case .bottomLeft: "Bottom Left Quarter"
        case .bottomRight: "Bottom Right Quarter"
        case .leftThird: "Left Third"
        case .centerThird: "Centre Third"
        case .rightThird: "Right Third"
        case .leftTwoThirds: "Left Two Thirds"
        case .rightTwoThirds: "Right Two Thirds"
        case .maximize: "Maximize"
        case .almostMaximize: "Almost Maximize"
        case .center: "Centre"
        case .restore: "Restore"
        case .previousDisplay: "Previous Display"
        case .nextDisplay: "Next Display"
        case .larger: "Larger"
        case .smaller: "Smaller"
        }
    }

    /// Fits under a 60-pt tile in the popover.
    var shortTitle: String {
        switch self {
        case .leftHalf: "Left"
        case .rightHalf: "Right"
        case .topHalf: "Top"
        case .bottomHalf: "Bottom"
        case .topLeft: "Top L"
        case .topRight: "Top R"
        case .bottomLeft: "Bottom L"
        case .bottomRight: "Bottom R"
        case .leftThird: "Left"
        case .centerThird: "Centre"
        case .rightThird: "Right"
        case .leftTwoThirds: "Left ⅔"
        case .rightTwoThirds: "Right ⅔"
        case .maximize: "Maximize"
        case .almostMaximize: "Almost"
        case .center: "Centre"
        case .restore: "Restore"
        case .previousDisplay: "Prev Display"
        case .nextDisplay: "Next Display"
        case .larger: "Larger"
        case .smaller: "Smaller"
        }
    }

    /// Symbol for layouts that aren't a fixed area of the screen (and for list rows).
    var symbol: String {
        switch self {
        case .leftHalf: "rectangle.lefthalf.filled"
        case .rightHalf: "rectangle.righthalf.filled"
        case .topHalf: "rectangle.tophalf.filled"
        case .bottomHalf: "rectangle.bottomhalf.filled"
        case .topLeft: "rectangle.inset.topleft.filled"
        case .topRight: "rectangle.inset.topright.filled"
        case .bottomLeft: "rectangle.inset.bottomleft.filled"
        case .bottomRight: "rectangle.inset.bottomright.filled"
        case .leftThird, .centerThird, .rightThird: "rectangle.split.3x1"
        case .leftTwoThirds, .rightTwoThirds: "rectangle.split.2x1"
        case .maximize: "rectangle.inset.filled"
        case .almostMaximize: "rectangle.center.inset.filled"
        case .center: "align.horizontal.center"
        case .restore: "arrow.uturn.backward"
        case .previousDisplay: "arrow.left.to.line"
        case .nextDisplay: "arrow.right.to.line"
        case .larger: "arrow.up.left.and.arrow.down.right"
        case .smaller: "arrow.down.right.and.arrow.up.left"
        }
    }

    /// The target area as a fraction of the screen, origin at the top left (y grows down).
    /// `nil` for layouts that depend on the window's current frame.
    var unitRect: CGRect? {
        let third: CGFloat = 1.0 / 3.0
        switch self {
        case .leftHalf: return CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case .rightHalf: return CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .topHalf: return CGRect(x: 0, y: 0, width: 1, height: 0.5)
        case .bottomHalf: return CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case .topLeft: return CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        case .topRight: return CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        case .bottomLeft: return CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        case .bottomRight: return CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .leftThird: return CGRect(x: 0, y: 0, width: third, height: 1)
        case .centerThird: return CGRect(x: third, y: 0, width: third, height: 1)
        case .rightThird: return CGRect(x: 2 * third, y: 0, width: third, height: 1)
        case .leftTwoThirds: return CGRect(x: 0, y: 0, width: 2 * third, height: 1)
        case .rightTwoThirds: return CGRect(x: third, y: 0, width: 2 * third, height: 1)
        case .maximize: return CGRect(x: 0, y: 0, width: 1, height: 1)
        case .almostMaximize: return CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9)
        default: return nil
        }
    }

    /// What the mini diagram highlights. Centre gets a nominal box; the rest show a symbol.
    var diagramRect: CGRect? {
        if let unitRect { return unitRect }
        if self == .center { return CGRect(x: 0.22, y: 0.2, width: 0.56, height: 0.6) }
        return nil
    }

    /// Defaults follow the ⌃⌥ conventions of popular window managers.
    var defaultShortcut: KeyboardShortcuts.Shortcut? {
        typealias Shortcut = KeyboardShortcuts.Shortcut
        let hyper: NSEvent.ModifierFlags = [.control, .option]
        switch self {
        case .leftHalf: return Shortcut(.leftArrow, modifiers: hyper)
        case .rightHalf: return Shortcut(.rightArrow, modifiers: hyper)
        case .topHalf: return Shortcut(.upArrow, modifiers: hyper)
        case .bottomHalf: return Shortcut(.downArrow, modifiers: hyper)
        case .topLeft: return Shortcut(.u, modifiers: hyper)
        case .topRight: return Shortcut(.i, modifiers: hyper)
        case .bottomLeft: return Shortcut(.j, modifiers: hyper)
        case .bottomRight: return Shortcut(.k, modifiers: hyper)
        case .leftThird: return Shortcut(.d, modifiers: hyper)
        case .centerThird: return Shortcut(.f, modifiers: hyper)
        case .rightThird: return Shortcut(.g, modifiers: hyper)
        case .leftTwoThirds: return Shortcut(.e, modifiers: hyper)
        case .rightTwoThirds: return Shortcut(.t, modifiers: hyper)
        case .maximize: return Shortcut(.return, modifiers: hyper)
        case .almostMaximize: return nil
        case .center: return Shortcut(.c, modifiers: hyper)
        case .restore: return Shortcut(.delete, modifiers: hyper)
        case .previousDisplay: return Shortcut(.leftArrow, modifiers: [.control, .option, .command])
        case .nextDisplay: return Shortcut(.rightArrow, modifiers: [.control, .option, .command])
        case .larger: return Shortcut(.equal, modifiers: hyper)
        case .smaller: return Shortcut(.minus, modifiers: hyper)
        }
    }

    /// One shortcut name per layout, created once so defaults are registered a single time.
    @MainActor
    private static let shortcutNames: [WindowLayout: KeyboardShortcuts.Name] = Dictionary(
        uniqueKeysWithValues: allCases.map { layout in
            (layout, KeyboardShortcuts.Name("windowLayout.\(layout.rawValue)", default: layout.defaultShortcut))
        }
    )

    @MainActor
    var shortcutName: KeyboardShortcuts.Name {
        Self.shortcutNames[self] ?? KeyboardShortcuts.Name("windowLayout.\(rawValue)")
    }

    /// "⌃⌥←", or nil when no shortcut is set.
    @MainActor
    var shortcutText: String? {
        KeyboardShortcuts.getShortcut(for: shortcutName)?.description
    }

    // MARK: - Geometry

    /// Maps a unit rect (top-left origin) into a Cocoa rect inside `visible`, leaving `gap`
    /// points at the screen edges and between neighbouring windows.
    static func frame(unit: CGRect, in visible: CGRect, gap: CGFloat) -> CGRect {
        let half = max(gap, 0) / 2
        let area = visible.insetBy(dx: half, dy: half)
        let rect = CGRect(
            x: area.minX + unit.minX * area.width,
            y: area.maxY - unit.maxY * area.height,
            width: unit.width * area.width,
            height: unit.height * area.height
        ).insetBy(dx: half, dy: half)
        return CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(),
                      width: rect.width.rounded(), height: rect.height.rounded())
    }
}
