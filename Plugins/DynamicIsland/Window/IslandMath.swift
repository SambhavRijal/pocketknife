import CoreGraphics

/// The island's sizing rules as plain numbers, with no views or system calls, so they can be
/// checked on their own.
///
/// "Room" is the free part of the menu bar beside the notch (or beside the screen's centre on a
/// display without one), up to the nearest app menu or menu bar icon.
enum IslandMath {
    struct Room: Equatable, Sendable {
        var left: CGFloat
        var right: CGFloat
        var smaller: CGFloat { min(left, right) }
    }

    struct Span: Equatable, Sendable {
        var start: CGFloat
        var end: CGFloat
    }

    /// Kept clear between the island and the nearest icon or menu.
    static let iconGap: CGFloat = 8
    /// The widest a wing may be when nothing is known about that side.
    static let unknownWing: CGFloat = 56
    /// From the island's edge to a glyph, and from a glyph to the notch.
    static let outerPadding: CGFloat = 9
    static let innerPadding: CGFloat = 4
    /// The camera and microphone dots' fixed place beside the notch.
    static let dotSlot: CGFloat = 19
    /// The same place when a glyph needs the rest of the wing.
    static let tightDotSlot: CGFloat = 13
    static let bubbleGap: CGFloat = 6
    static let bubbleSpacing: CGFloat = 5
    static let idlePillWidth: CGFloat = 64

    // MARK: - Measuring

    /// Free space on each side of the notch. `notchMin == notchMax` on a display without one.
    /// Things completely behind the notch can't be reached anyway, so they don't count.
    static func room(notchMin: CGFloat, notchMax: CGFloat, displayMin: CGFloat, displayMax: CGFloat,
                     obstacles: [Span]) -> Room {
        var left = notchMin - displayMin
        var right = displayMax - notchMax
        for item in obstacles where item.end > displayMin && item.start < displayMax && item.end > item.start {
            if item.start < notchMin { left = min(left, notchMin - item.end) }
            if item.end > notchMax { right = min(right, item.start - notchMax) }
        }
        return Room(left: max(0, left), right: max(0, right))
    }

    // MARK: - Around the notch

    struct Compact: Equatable {
        /// Widths of the glyphs; 0 = dropped.
        var leading: CGFloat = 0
        var trailing: CGFloat = 0
        /// The whole wing on each side of the notch, without the shoulder curve.
        var leftWing: CGFloat = 0
        var rightWing: CGFloat = 0
        var dotsOnRight = false
        var dotsOnLeft = false
        /// How wide the dots' place is.
        var dotWidth: CGFloat = dotSlot
        var shoulder: CGFloat = 0

        var isEmpty: Bool { leftWing == 0 && rightWing == 0 }
    }

    /// Fits the dots and both glyphs beside the notch. The dots go next to the left glyph if they
    /// fit there, so they never push out the time or the pause sign on the right. Without that
    /// room they get their space first; a glyph that doesn't fit is left out, never squashed.
    static func compact(leading: CGFloat, trailing: CGFloat, dots: Bool, room: Room) -> Compact {
        var fit = Compact()
        let shoulder = min(6, max(0, room.smaller - iconGap))
        let leftLimit = max(0, room.left - iconGap - shoulder)
        let rightLimit = max(0, room.right - iconGap - shoulder)

        let beside = leftLimit - outerPadding - leading
        if dots, leading > 0, beside >= tightDotSlot {
            fit.dotsOnLeft = true
            fit.dotWidth = min(dotSlot, beside)
        } else {
            fit.dotsOnRight = dots && dotSlot <= rightLimit
            fit.dotsOnLeft = dots && !fit.dotsOnRight && dotSlot <= leftLimit
        }

        func wing(_ glyph: CGFloat, _ hasDots: Bool) -> CGFloat {
            if glyph <= 0 { return hasDots ? fit.dotWidth : 0 }
            return outerPadding + glyph + (hasDots ? fit.dotWidth : innerPadding)
        }
        if wing(leading, fit.dotsOnLeft) <= leftLimit { fit.leading = leading }
        if wing(trailing, fit.dotsOnRight) <= rightLimit { fit.trailing = trailing }
        fit.leftWing = wing(fit.leading, fit.dotsOnLeft)
        fit.rightWing = wing(fit.trailing, fit.dotsOnRight)
        fit.shoulder = fit.isEmpty ? 0 : shoulder
        return fit
    }

    // MARK: - Pill

    struct Pill: Equatable {
        var leading: CGFloat = 0
        var title: CGFloat = 0
        var trailing: CGFloat = 0
        var showsDots = false
        /// 0 = there's no room for a pill at all.
        var width: CGFloat = 0
    }

    /// The widest a centred pill may be.
    static func pillLimit(_ room: Room) -> CGFloat { max(0, 2 * (room.smaller - iconGap)) }

    /// Fits a pill around the centre: the title shortens first, then goes; then the right glyph,
    /// then the left one, so the dots stay longest.
    static func pill(leading: CGFloat, title: CGFloat, trailing: CGFloat, dots: Bool, extra: CGFloat,
                     smallest: CGFloat, room: Room) -> Pill {
        let limit = pillLimit(room)
        let slot = dots ? dotSlot : 0

        func width(_ leading: CGFloat, _ title: CGFloat, _ trailing: CGFloat) -> CGFloat {
            max(smallest, leading + title + trailing + slot + 2 * outerPadding)
        }

        let full = width(leading, title, trailing)
        if full <= limit {
            return Pill(leading: leading, title: title, trailing: trailing, showsDots: dots,
                        width: min(limit, full + extra))
        }
        let shortTitle = title - (full - limit)
        if shortTitle >= 60 {
            return Pill(leading: leading, title: shortTitle, trailing: trailing, showsDots: dots, width: limit)
        }
        for (left, right) in [(leading, trailing), (leading, 0), (0, 0)] {
            guard left > 0 || right > 0 || dots else { continue }
            let needed = width(left, 0, right)
            if needed <= limit {
                return Pill(leading: left, title: 0, trailing: right, showsDots: dots, width: needed)
            }
        }
        return Pill()
    }

    /// The pill shown when nothing is live: `wanted` wide, or as much of it as fits.
    static func idlePill(wanted: CGFloat, dots: Bool, smallest: CGFloat, room: Room) -> Pill {
        let width = min(wanted + (dots ? dotSlot : 0), pillLimit(room))
        guard width >= smallest else { return Pill() }
        return Pill(showsDots: dots, width: width)
    }

    // MARK: - Beside the island

    /// How many bubbles fit to the right of the island. `taken` is how far it already reaches.
    static func bubbleCount(wanted: Int, size: CGFloat, taken: CGFloat, room: CGFloat) -> Int {
        var count = max(0, wanted)
        while count > 0 {
            let width = bubbleGap + CGFloat(count) * size + CGFloat(count - 1) * bubbleSpacing
            if taken + width <= room - iconGap { return count }
            count -= 1
        }
        return 0
    }

    // MARK: - The outline

    /// Radii of the open body, capped so the outline morphs cleanly from the closed island.
    struct Corners: Equatable {
        var joint: CGFloat
        var top: CGFloat
        var bottom: CGFloat
    }

    /// `overhang` is how far the body sticks out past the neck on that side.
    static func corners(overhang: CGFloat, bodyWidth: CGFloat, bodyHeight: CGFloat, neckHeight: CGFloat,
                        joint: CGFloat, top: CGFloat, bottom: CGFloat) -> Corners {
        let half = max(0, bodyHeight / 2)
        return Corners(joint: max(0, min(joint, overhang / 2, neckHeight / 2)),
                       top: max(0, min(top, overhang / 2, half)),
                       bottom: max(0, min(bottom, half, bodyWidth / 2)))
    }
}
