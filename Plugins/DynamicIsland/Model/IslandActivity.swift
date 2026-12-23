import AppKit
import SwiftUI

/// What one side of the compact island shows.
enum IslandGlyph: Equatable {
    case none
    case symbol(String, Color)
    case text(String, Color)
    case image(NSImage)
    /// An app's icon, by bundle id or by the path of the .app.
    case appIcon(String)
    /// Animated bars; the Bool is whether it's moving.
    case waveform(Color, Bool)
    /// A progress ring, 0…1.
    case ring(Double, Color)
    /// A level bar, 0…1 (volume, brightness).
    case bar(Double, Color)
    /// Battery level 0…1 and whether it's charging.
    case battery(Double, Bool)
    /// Counts down to a date.
    case countdown(Date, Color)
    /// Counts up from a date.
    case stopwatch(Date, Color)
    case dot(Color)

    /// Width of its short form ("25m", "90%", a short bar), for a tight spot beside the notch.
    var shortWidth: CGFloat? {
        switch self {
        case .countdown, .stopwatch, .battery, .bar: 30
        default: nil
        }
    }

    /// Width it wants beside the notch, before text scaling.
    var preferredWidth: CGFloat {
        switch self {
        case .none: 0
        case .bar: 64
        case .text(let string, _): min(104, max(26, CGFloat(string.count) * 7))
        // As wide as the time left needs, so it still fits beside a notch with icons close by.
        case .countdown(let date, _):
            switch date.timeIntervalSinceNow {
            case ..<600: 31
            case ..<3600: 35
            default: 50
            }
        case .stopwatch: 50
        case .battery: 58
        default: 26
        }
    }
}

/// A button an activity offers in the open island.
struct IslandAction: Identifiable, Equatable {
    let id: String
    let title: String
    let symbol: String
    var isProminent = false
    let run: @MainActor () -> Void

    static func == (lhs: IslandAction, rhs: IslandAction) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.symbol == rhs.symbol
    }
}

/// One live thing the island can show, like an iPhone Live Activity.
struct IslandActivity: Identifiable, Equatable {
    var id: String
    var kind: ActivityKind
    var leading: IslandGlyph
    var trailing: IslandGlyph
    var title: String
    var subtitle: String?
    /// Goes away on its own after the kind's duration.
    var isTransient: Bool
    /// Wins over everything else (low battery, a meeting starting).
    var isCritical = false
    var actions: [IslandAction] = []
    var started = Date()

    init(id: String? = nil, kind: ActivityKind, leading: IslandGlyph, trailing: IslandGlyph,
         title: String, subtitle: String? = nil, isTransient: Bool? = nil, isCritical: Bool = false,
         actions: [IslandAction] = []) {
        self.id = id ?? kind.rawValue
        self.kind = kind
        self.leading = leading
        self.trailing = trailing
        self.title = title
        self.subtitle = subtitle
        self.isTransient = isTransient ?? kind.isTransient
        self.isCritical = isCritical
        self.actions = actions
    }
}

/// Where a source stands, shown in Settings.
enum SourceStatus: Equatable {
    case off
    case running
    case unavailable(String)
    case needsPermission(String)

    var text: String {
        switch self {
        case .off: "Off"
        case .running: "Running"
        case .unavailable(let why): why
        case .needsPermission(let what): "Needs \(what) permission"
        }
    }

    var color: Color {
        switch self {
        case .off: .secondary
        case .running: .green
        case .unavailable: .orange
        case .needsPermission: .red
        }
    }
}

/// Something that watches the system and publishes activities. It does nothing, and costs
/// nothing, until `start()`; `stop()` must release everything it holds.
@MainActor
protocol IslandSource: AnyObject {
    var name: String { get }
    var status: SourceStatus { get }
    func start()
    func stop()
}
