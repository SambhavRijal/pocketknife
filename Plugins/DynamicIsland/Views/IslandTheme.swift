import AppKit
import SwiftUI

/// The open island's sizes, colours and motion. Views use these names, not raw numbers.
@MainActor
enum IslandTheme {
    // MARK: - Type

    enum TextRole {
        case display, title, body, label, detail, caption, code

        /// Points before the text size setting.
        var size: CGFloat {
            switch self {
            case .display: 30
            case .title: 17
            case .body: 14
            case .label, .detail, .code: 13
            case .caption: 11.5
            }
        }

        var weight: Font.Weight {
            switch self {
            case .display, .title, .label: .semibold
            case .body, .detail, .caption: .medium
            case .code: .regular
            }
        }

        fileprivate var nsWeight: NSFont.Weight {
            switch self {
            case .display, .title, .label: .semibold
            case .body, .detail, .caption: .medium
            case .code: .regular
            }
        }
    }

    /// The text size setting, kept in a range the panels have room for.
    static var textScale: CGFloat {
        CGFloat(min(max(IslandSettings.shared.config.textScale, 0.85), 1.4))
    }

    /// Text never gets smaller than the caption size, whatever the setting.
    static func size(_ role: TextRole) -> CGFloat {
        max(TextRole.caption.size, role.size * textScale)
    }

    static func font(_ role: TextRole) -> Font {
        .system(size: size(role), weight: role.weight, design: role == .code ? .monospaced : .rounded)
    }

    /// For SF Symbols, which keep their size so rows and buttons stay aligned.
    static func icon(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold)
    }

    /// The same font for AppKit, to measure text before laying it out.
    static func nsFont(_ role: TextRole) -> NSFont {
        let points = size(role)
        if role == .code { return .monospacedSystemFont(ofSize: points, weight: role.nsWeight) }
        let base = NSFont.systemFont(ofSize: points, weight: role.nsWeight)
        guard let rounded = base.fontDescriptor.withDesign(.rounded) else { return base }
        return NSFont(descriptor: rounded, size: points) ?? base
    }

    static func width(of text: String, _ role: TextRole) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: nsFont(role)]).width.rounded(.up)
    }

    static func lineHeight(_ role: TextRole) -> CGFloat {
        let font = nsFont(role)
        return (font.ascender - font.descender + font.leading).rounded(.up)
    }

    // MARK: - Colour

    static var highContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }

    nonisolated static let shell = Color.black
    nonisolated static let ink = Color(red: 1, green: 0.97, blue: 0.93)
    nonisolated static let inkSoft = Color(red: 1, green: 0.97, blue: 0.93).opacity(0.72)
    static var inkFaint: Color { ink.opacity(highContrast ? 0.75 : 0.56) }
    static var surface: Color { ink.opacity(highContrast ? 0.16 : 0.08) }
    static var surfaceHover: Color { ink.opacity(highContrast ? 0.22 : 0.14) }
    static var surfacePress: Color { ink.opacity(highContrast ? 0.28 : 0.20) }
    nonisolated static let track = Color(red: 1, green: 0.97, blue: 0.93).opacity(0.18)
    nonisolated static let live = Color(red: 0.20, green: 0.84, blue: 0.29)
    nonisolated static let attention = Color(red: 1, green: 0.72, blue: 0.30)
    nonisolated static let micDot = Color(red: 1, green: 0.62, blue: 0.04)
    nonisolated static let danger = Color(red: 1, green: 0.42, blue: 0.38)

    /// A tint from artwork or a calendar, lightened until it reads on black (4.5:1).
    static func legible(_ color: Color) -> Color {
        guard let source = NSColor(color).usingColorSpace(.sRGB) else { return ink }
        let start: [CGFloat] = [source.redComponent, source.greenComponent, source.blueComponent]
        let goal: [CGFloat] = [1, 0.97, 0.93]
        var mixed = start
        var step = 0
        while luminance(mixed) < 0.18, step < 10 {
            step += 1
            let amount = CGFloat(step) / 10
            for index in 0..<3 {
                mixed[index] = start[index] + (goal[index] - start[index]) * amount
            }
        }
        return Color(red: Double(mixed[0]), green: Double(mixed[1]), blue: Double(mixed[2]))
    }

    private static func luminance(_ rgb: [CGFloat]) -> CGFloat {
        let linear = rgb.map { (value: CGFloat) -> CGFloat in
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    // MARK: - Space and shape

    nonisolated static let spaceXS: CGFloat = 4
    nonisolated static let spaceS: CGFloat = 8
    nonisolated static let spaceM: CGFloat = 12
    nonisolated static let spaceL: CGFloat = 16
    nonisolated static let bodyPadding: CGFloat = 16
    nonisolated static let shellBottomRadius: CGFloat = 30
    nonisolated static let shellTopRadius: CGFloat = 22
    nonisolated static let neckJoint: CGFloat = 10
    nonisolated static let cardRadius: CGFloat = 14
    nonisolated static let innerRadius: CGFloat = 8
    nonisolated static let rowHeight: CGFloat = 48
    nonisolated static let rowSpacing: CGFloat = 6
    nonisolated static let tabRowHeight: CGFloat = 40
    nonisolated static let panelMaxHeight: CGFloat = 320

    // MARK: - Motion

    /// Asked for by the system or in the island's own settings.
    static var reduceMotion: Bool {
        let motion = IslandSettings.shared.config.motion
        return motion == .reduced || motion == .none || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private static func motion(_ full: Animation) -> Animation? {
        if IslandSettings.shared.config.motion == .none { return nil }
        return reduceMotion ? .easeInOut(duration: 0.18) : full
    }

    static var open: Animation? { motion(.spring(duration: 0.44, bounce: 0.14)) }
    static var close: Animation? { motion(.spring(duration: 0.28, bounce: 0)) }
    static var shift: Animation? { motion(.spring(duration: 0.30, bounce: 0.12)) }
    static var swap: Animation? { motion(.smooth(duration: 0.22)) }
    static var hover: Animation? { motion(.easeOut(duration: 0.12)) }
    static var press: Animation? { motion(.spring(duration: 0.20, bounce: 0.3)) }

    /// How one panel replaces another.
    static var swapTransition: AnyTransition {
        reduceMotion ? .opacity : AnyTransition(.blurReplace)
    }
}
