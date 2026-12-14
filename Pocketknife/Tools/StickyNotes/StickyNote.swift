import AppKit
import SwiftUI
import PocketknifeKit

/// One sticky note: its text, colour, window frame and whether it floats above other windows.
/// Saved as JSON by `StickyNotes`.
struct StickyNote: Codable, Identifiable, Equatable {
    var id = UUID()
    var text = ""
    var color: StickyColor = .yellow
    /// Window frame in screen coordinates (bottom-left origin, like `NSWindow.frame`).
    var frame: CGRect
    /// Float above other apps' windows.
    var isPinned = true
    /// Shown on screen. Hidden notes stay saved and can be shown again from the Toggles tab.
    var isVisible = true
    var created = Date()
    var modified = Date()

    /// The first non-empty line, for lists and window titles.
    var title: String {
        let line = text
            .split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        return line ?? "Empty note"
    }

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// The note colours: a stronger header colour and a soft paper colour for the body.
enum StickyColor: String, Codable, CaseIterable, Identifiable {
    case yellow, blue, green, pink, purple, gray

    var id: String { rawValue }

    var title: String { rawValue.capitalized }

    /// Header bar and the colour dot in lists.
    var header: Color {
        switch self {
        case .yellow: Color(red: 0.98, green: 0.80, blue: 0.22)
        case .blue: Color(red: 0.42, green: 0.68, blue: 0.98)
        case .green: Color(red: 0.45, green: 0.82, blue: 0.48)
        case .pink: Color(red: 0.98, green: 0.52, blue: 0.70)
        case .purple: Color(red: 0.70, green: 0.56, blue: 0.98)
        case .gray: Color(red: 0.66, green: 0.68, blue: 0.72)
        }
    }

    /// The paper behind the text.
    var paper: Color {
        switch self {
        case .yellow: Color(red: 1.00, green: 0.96, blue: 0.72)
        case .blue: Color(red: 0.86, green: 0.93, blue: 1.00)
        case .green: Color(red: 0.87, green: 0.97, blue: 0.86)
        case .pink: Color(red: 1.00, green: 0.89, blue: 0.93)
        case .purple: Color(red: 0.93, green: 0.89, blue: 1.00)
        case .gray: Color(red: 0.93, green: 0.93, blue: 0.94)
        }
    }
}
