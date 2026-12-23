import AppKit
import SwiftUI

/// How things move in Pocketknife: the Dynamic Island's own timings, so the menu, Settings and
/// every tool feel like one app. Use these names, not raw durations.
///
/// The Tool Store's tools compile their own copy of this file (see project.yml) instead of using
/// the one in PocketknifeKit, so an updated tool still loads in an older Pocketknife.
@MainActor
public enum PKMotion {
    public static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private static func motion(_ full: Animation) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.18) : full
    }

    /// The springs as plain values, for windows that are resized frame by frame.
    public static let shiftSpring = Spring(duration: 0.30, bounce: 0.12)

    /// Something appears: a ring, a panel.
    public static var open: Animation { motion(.spring(duration: 0.44, bounce: 0.14)) }
    /// Something goes away.
    public static var close: Animation { motion(.spring(duration: 0.28, bounce: 0)) }
    /// A selection moves, a section unfolds.
    public static var shift: Animation { motion(.spring(shiftSpring)) }
    /// One page or value replaces another.
    public static var swap: Animation { motion(.smooth(duration: 0.22)) }
    public static var hover: Animation { motion(.easeOut(duration: 0.12)) }
    public static var press: Animation { motion(.spring(duration: 0.20, bounce: 0.3)) }

    /// How one small view replaces another in the same place.
    public static var swapTransition: AnyTransition {
        reduceMotion ? .opacity : AnyTransition(.blurReplace)
    }

    /// For whole pages, which hold AppKit controls that can't blur: the old page is gone before
    /// the new one rises in, so their text never overlaps.
    public static var pageTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 8)).animation(.smooth(duration: 0.24).delay(0.06)),
            removal: .opacity.animation(.easeOut(duration: 0.07))
        )
    }

    /// Rows and cards that unfold under something.
    public static var unfoldTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6))
    }
}

/// Buttons give a little under the pointer, like the island's. The give is a few points at most,
/// so a full-width row doesn't jump while a small icon still visibly presses.
public struct PKPressStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        PKPressBody(configuration: configuration)
    }
}

private struct PKPressBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shrinks = configuration.isPressed && !PKMotion.reduceMotion
        configuration.label
            .visualEffect { content, proxy in
                content.scaleEffect(shrinks ? max(0.94, 1 - 4 / max(proxy.size.width, 1)) : 1)
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .animation(PKMotion.press, value: configuration.isPressed)
    }
}
