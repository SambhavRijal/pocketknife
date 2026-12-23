import AppKit
import SwiftUI

/// Every movement the island makes, in one place. Views use these names and never their own
/// timings, so all the tabs feel the same.
///
/// - `open`, `close`: the island itself, and anything that unfolds or folds away
/// - `shift`: things that move, appear or leave inside a panel
/// - `swap`: one thing replacing another in the same place
/// - `hover`, `press`: answering the pointer
/// - `tick`: a line that follows the time, a second at a time
@MainActor
extension IslandTheme {
    /// Asked for by the system or in the island's own settings.
    static var reduceMotion: Bool {
        let motion = IslandSettings.shared.config.motion
        return motion == .reduced || motion == .none || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private static func motion(_ full: Animation) -> Animation? {
        if IslandSettings.shared.config.motion == .none { return nil }
        return reduceMotion ? .easeInOut(duration: 0.18) : full
    }

    /// The island follows the motion style picked in Settings. Opening unfolds with a small, capped
    /// swing; closing has no bounce and is a little faster, so it never lingers.
    static var open: Animation? {
        switch IslandSettings.shared.config.motion {
        case .apple: motion(.spring(response: 0.42, dampingFraction: 0.78))
        case .snappy: motion(.spring(response: 0.26, dampingFraction: 0.92))
        default: motion(.spring(duration: 0.44, bounce: 0.14))
        }
    }

    static var close: Animation? {
        switch IslandSettings.shared.config.motion {
        case .apple: motion(.spring(response: 0.42, dampingFraction: 0.9))
        case .snappy: motion(.spring(response: 0.26, dampingFraction: 0.92))
        default: motion(.spring(duration: 0.28, bounce: 0))
        }
    }

    static var shift: Animation? { motion(.spring(duration: 0.30, bounce: 0.12)) }
    static var swap: Animation? { motion(.smooth(duration: 0.22)) }
    static var hover: Animation? { motion(.easeOut(duration: 0.12)) }
    static var press: Animation? { motion(.spring(duration: 0.20, bounce: 0.3)) }
    static var tick: Animation? { reduceMotion ? nil : .linear(duration: 1) }

    /// How one panel, or one glyph beside the notch, replaces another.
    static var swapTransition: AnyTransition {
        (reduceMotion ? AnyTransition.opacity : AnyTransition(IslandBlur())).animation(swap)
    }

    /// How a row, a card or a button joins a panel and leaves it.
    static var itemTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity)
    }

    /// The open island's content: it sharpens out of a blur and drops into place once the shape is
    /// mostly open, and leaves fast so the shape can close.
    static var bodyTransition: AnyTransition {
        guard !reduceMotion else { return AnyTransition.opacity.animation(swap) }
        return .asymmetric(
            insertion: AnyTransition(IslandBlur(drop: 10))
                .animation(.spring(duration: 0.38, bounce: 0.1).delay(0.08)),
            removal: AnyTransition.opacity
                .animation(.easeIn(duration: 0.12)))
    }
}

/// Sharpens out of a blur, and back into one. Unlike the system's blur it never scales: a list
/// inside would keep that as a scroll offset and open a few points down.
private struct IslandBlur: Transition {
    /// How far above its place it starts.
    var drop: CGFloat = 0

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .blur(radius: phase.isIdentity ? 0 : 8)
            .opacity(phase.isIdentity ? 1 : 0)
            .offset(y: phase == .willAppear ? -drop : 0)
    }
}
