import SwiftUI

/// Which of the camera and microphone dots show.
struct PrivacyDotState: Equatable {
    var camera = false
    var microphone = false
    var isEmpty: Bool { !camera && !microphone }
}

/// All the island's sizes on one display for one moment, worked out in one place. The view draws
/// from it, and the window uses it to tell whether the pointer is on the island.
///
/// x is measured from the panel's left edge and y from its top. What's at menu bar height (the
/// "neck": the closed island) never moves or widens when the island opens; the body unfolds below.
@MainActor
struct IslandLayout {
    /// Kept free at the panel's sides.
    private static let edgeMargin: CGFloat = 8

    let expanded: Bool
    let isPill: Bool
    /// What fills the wings; nil when nothing is live or nothing of it fits.
    let primary: IslandActivity?
    let bubbles: [IslandActivity]
    let scale: CGFloat
    let isVisible: Bool
    let showsRest: Bool

    // The outline.
    let originX: CGFloat
    let topOffset: CGFloat
    let width: CGFloat
    let height: CGFloat
    let topRadius: CGFloat
    let bottomRadius: CGFloat
    let bodyTopRadius: CGFloat
    let neckLeading: CGFloat
    let neckTrailing: CGFloat
    let neckHeight: CGFloat
    let joint: CGFloat
    let topSlop: CGFloat
    /// Where shadow and glow may start, from the island's top; nil = anywhere.
    let shadowTop: CGFloat?

    // The row at menu bar height.
    let showsRow: Bool
    /// Where the row starts inside the outline.
    let rowX: CGFloat
    let rowWidth: CGFloat
    let rowHeight: CGFloat
    let notchWidth: CGFloat
    let leftWing: CGFloat
    let rightWing: CGFloat
    let leadingWidth: CGFloat
    let titleWidth: CGFloat
    let trailingWidth: CGFloat
    /// Only the short form of the right glyph fits.
    let trailingIsShort: Bool
    let dotsOnLeft: Bool
    let dotsOnRight: Bool
    let dotWidth: CGFloat

    // The open body.
    let topInset: CGFloat
    let barWidth: CGFloat?
    let openMinHeight: CGFloat?

    /// The bubbles keep one size and one place, whether the island is touched, open or closed.
    let bubbleSize: CGFloat
    private let freeMinX: CGFloat
    private let freeMaxX: CGFloat
    private let windowMinX: CGFloat
    private let screenMaxY: CGFloat
    private let barHeight: CGFloat
    private let avoids: Bool

    init(display: IslandDisplayModel) {
        let center = IslandCenter.shared
        let config = IslandSettings.shared.config
        let geometry = display.geometry
        let standAside = display.style == .standAside
        let open = center.isExpanded(on: display.displayID)
        // "Around the notch" on a screen without one draws a small notch of its own.
        let pill = display.style == .pill || standAside
        let fakeNotch = !pill && !geometry.hasNotch
        let avoidsIcons = config.avoidMenuBarIcons && !standAside
        let pillSize = pill ? CGFloat(min(max(config.pillSize, 0.7), 1.8)) : 1
        // The bar's height is fixed, so larger text may only grow what's in it a little.
        let textScale = CGFloat(min(max(config.textScale, 0.85), 1.1)) * pillSize
        let notchX = geometry.notchMidX - display.windowMinX

        // Free space, from the notch's edges. Without limits it's only the panel's own width.
        let panelRoom = IslandWindowController.panelSize.width / 2 - geometry.notchWidth / 2 - Self.edgeMargin
        var room = IslandMath.Room(left: panelRoom, right: panelRoom)
        if avoidsIcons {
            let free = MenuBarSpace.shared.room(on: display.displayID)
            room = IslandMath.Room(left: min(room.left, free.left), right: min(room.right, free.right))
        }
        freeMinX = notchX - geometry.notchWidth / 2 - room.left
        freeMaxX = notchX + geometry.notchWidth / 2 + room.right

        // A drawn notch takes its width out of that space, and shrinks if it has to.
        var notch = geometry.notchWidth
        if fakeNotch {
            notch = min(CGFloat(min(max(config.smallNotchWidth, 80), 320)), IslandMath.pillLimit(room))
            room = IslandMath.Room(left: max(0, room.left - notch / 2), right: max(0, room.right - notch / 2))
        }
        let fakeNotchFits = !fakeNotch || notch >= 40
        let bar = fakeNotch ? CGFloat(min(max(config.smallNotchHeight, 20), 44)) : geometry.barHeight

        // In full screen, the rule decides what may still show.
        var main = center.primary
        var others = center.bubbles
        var dots = config.privacyDots ? display.dots : PrivacyDotState()
        if display.isFullScreen {
            switch config.fullScreen {
            case .hide:
                main = nil
                others = []
                dots = PrivacyDotState()
            case .importantOnly:
                if let current = main {
                    let kinds: Set<ActivityKind> = [.calendar, .timer, .volumeHUD, .brightnessHUD]
                    if !current.isCritical, !kinds.contains(current.kind) { main = nil }
                }
                others = []
            case .always:
                break
            }
        }

        // Peek and the magnet: only taller while keeping clear of icons, a little wider otherwise.
        let peek = display.isHovering && !open && config.openTrigger != .shortcut
        let pull = open || peek || !config.magnetic ? 0 : CGFloat(center.pull[display.displayID] ?? 0)
        let base = pill ? (max(26, geometry.barHeight - 4) * pillSize).rounded() : bar
        let closedHeight = base + (peek ? 3 : 0) + (4 * pull).rounded()
        // Not with bubbles beside it: it would grow over them.
        let swell = avoidsIcons || open || !others.isEmpty ? 0 : (peek ? 6 : 0) + (9 * pull).rounded()

        // The closed island, which is also the open one's neck.
        let leading = main.map { ($0.leading.preferredWidth * textScale).rounded(.up) } ?? 0
        let trailing = main.map { ($0.trailing.preferredWidth * textScale).rounded(.up) } ?? 0
        let hasRest = config.rest != .none && main == nil
        let restWidth = (58 * textScale).rounded(.up)
        var glyphs = (leading: CGFloat(0), title: CGFloat(0), trailing: CGFloat(0))
        var wings = (left: CGFloat(0), right: CGFloat(0))
        var dotSides = (left: false, right: false)
        var dotSlot = IslandMath.dotSlot
        var shoulder: CGFloat = 0
        var neckWidth: CGFloat = 0
        var restFits = false
        var isShort = false

        if pill {
            var fit = IslandMath.Pill()
            if let main {
                let title = min(170, max(60, CGFloat(main.title.count) * 6.8 * textScale)) + 16
                fit = IslandMath.pill(leading: leading, title: title.rounded(.up), trailing: trailing,
                                      dots: !dots.isEmpty, extra: CGFloat(min(max(config.pillExtraWidth, 0), 200)),
                                      smallest: base, room: room)
            } else {
                // An idle pill on displays without a notch, so the island can be found and opened
                // there. The dots bring it out too, and so does opening the island.
                let idle = !standAside && config.pillAtRest && !(display.isFullScreen && config.fullScreen != .always)
                if idle || (!dots.isEmpty && !standAside) || (open && !standAside) {
                    let wanted = (hasRest ? restWidth + 24 : IslandMath.idlePillWidth * pillSize)
                        + CGFloat(min(max(config.pillExtraWidth, 0), 200))
                    fit = IslandMath.idlePill(wanted: wanted, dots: !dots.isEmpty, smallest: base, room: room)
                    let slot = fit.showsDots ? IslandMath.dotSlot : 0
                    restFits = hasRest && fit.width - slot >= restWidth + 2 * IslandMath.outerPadding
                    if restFits { glyphs.trailing = restWidth }
                }
            }
            if main != nil { glyphs = (fit.leading, fit.title, fit.trailing) }
            dotSides.right = fit.showsDots
            neckWidth = fit.width
        } else if fakeNotchFits {
            // At rest an accessory sits on the right, with the same empty space on the left.
            var fit = IslandMath.compact(leading: hasRest ? restWidth : leading,
                                         trailing: hasRest ? restWidth : trailing,
                                         dots: !dots.isEmpty, room: room)
            if fit.trailing == 0, let short = main?.trailing.shortWidth {
                // "25m" beats no time at all.
                fit = IslandMath.compact(leading: leading, trailing: (short * textScale).rounded(.up),
                                         dots: !dots.isEmpty, room: room)
                isShort = fit.trailing > 0
            }
            glyphs = (fit.leading, 0, fit.trailing)
            wings = (fit.leftWing, fit.rightWing)
            dotSides = (fit.dotsOnLeft, fit.dotsOnRight)
            dotSlot = fit.dotWidth
            shoulder = fit.shoulder
            restFits = hasRest && fit.trailing > 0
            neckWidth = wings.left + notch + wings.right
        }
        let hasGlyphs = glyphs.leading > 0 || glyphs.title > 0 || glyphs.trailing > 0
        let neckMin = pill ? notchX - neckWidth / 2 : notchX - notch / 2 - wings.left

        // Open, the body hangs below the neck. Without a menu bar (or without any room in it)
        // there's no neck, only a rounded panel.
        let floats = open && (standAside || (pill && (display.isFullScreen || !avoidsIcons || neckWidth <= 0))
                              || !fakeNotchFits)
        let hasNeck = open && !floats && avoidsIcons
        let pillOffset = max(0, ((geometry.barHeight - base) / 2).rounded(.down))
        let offset: CGFloat
        if standAside {
            offset = geometry.barHeight + 6
        } else if floats {
            // In a menu bar without room, open under it instead.
            offset = avoidsIcons && !display.isFullScreen ? geometry.barHeight + 6 : 6
        } else {
            offset = pill ? pillOffset : 0
        }
        let ledge = max(base, geometry.barHeight - offset)

        // Never narrower than the neck, with enough of a step for the curves between them.
        let reach = max(notchX - neckMin, neckMin + neckWidth - notchX)
        let bodyWidth = min(max(IslandTheme.openWidth, hasNeck ? 2 * reach + 40 : 0),
                            IslandWindowController.panelSize.width - 2 * Self.edgeMargin)
        let bodyMin = notchX - bodyWidth / 2, bodyMax = notchX + bodyWidth / 2

        expanded = open
        isPill = pill || floats
        primary = main != nil && hasGlyphs ? main : nil
        scale = textScale
        showsRest = restFits
        avoids = avoidsIcons
        windowMinX = display.windowMinX
        screenMaxY = geometry.screenFrame.maxY
        barHeight = geometry.barHeight
        notchWidth = notch
        leftWing = wings.left
        rightWing = wings.right
        leadingWidth = glyphs.leading
        titleWidth = glyphs.title
        trailingWidth = glyphs.trailing
        trailingIsShort = isShort
        dotsOnLeft = dotSides.left && !floats
        dotsOnRight = dotSides.right && !floats
        dotWidth = dotSlot
        topOffset = offset
        height = open ? ledge : closedHeight
        rowHeight = open ? base : closedHeight
        rowWidth = neckWidth
        showsRow = !floats && neckWidth > 0
        neckHeight = floats ? 0 : ledge
        bodyTopRadius = 20
        // The curve into the body flares out at menu bar height, so it stays in the free space too.
        joint = max(0, min(10, neckMin - freeMinX, freeMaxX - neckMin - neckWidth))

        if open {
            topRadius = floats ? 0 : shoulder
            bottomRadius = 24
            originX = bodyMin - topRadius
            width = bodyWidth + 2 * topRadius
            neckLeading = hasNeck ? max(0, neckMin - bodyMin) : 0
            neckTrailing = hasNeck ? max(0, bodyMax - neckMin - neckWidth) : 0
        } else {
            // At rest the island is exactly the hardware notch: no shoulders, the notch's own corners.
            topRadius = pill ? 0 : shoulder
            bottomRadius = pill ? base / 2 : (shoulder == 0 && !peek ? 8 : 10)
            originX = neckMin - topRadius - swell
            width = neckWidth + 2 * (topRadius + swell)
            neckLeading = 0
            neckTrailing = 0
        }
        rowX = neckMin - originX

        topInset = floats ? 6 : ledge
        barWidth = hasNeck ? neckWidth : nil
        let minimum = CGFloat(min(max(config.openMinHeight, 0), 360))
        openMinHeight = minimum > 0 ? minimum : nil
        // Near the screen's edge the gap above counts too: the pointer often rests right up there.
        topSlop = floats && offset <= 6 ? offset : 0
        shadowTop = avoidsIcons ? geometry.barHeight - offset : nil

        bubbleSize = base
        if floats || neckWidth <= 0 || (open && !hasNeck) {
            bubbles = []
        } else {
            let taken = pill ? neckWidth / 2 : wings.right
            bubbles = Array(others.prefix(IslandMath.bubbleCount(wanted: others.count, size: base,
                                                                 taken: taken + swell, room: room.right)))
        }

        // A pill (or the stand-aside drop-down) only exists while something is live.
        isVisible = config.enabled && (open || (neckWidth > 0 && (!standAside || main != nil)))
            && !(display.isFullScreen && config.fullScreen == .hide && !open)
    }

    /// Left edge of a bubble, from the island's own left edge.
    var bubblesX: CGFloat { rowX + rowWidth + IslandMath.bubbleGap }

    var shape: IslandShape {
        IslandShape(topRadius: topRadius, bottomRadius: bottomRadius, isPill: isPill, neckLeading: neckLeading,
                    neckTrailing: neckTrailing, neckHeight: neckHeight, joint: joint, bodyTopRadius: bodyTopRadius)
    }

    /// Whether a point in the panel is on the island or one of its bubbles.
    func contains(_ point: CGPoint, openHeight: CGFloat) -> Bool {
        guard isVisible else { return false }
        let top = topOffset - max(topSlop, 1)
        func inside(_ minX: CGFloat, _ maxX: CGFloat, _ minY: CGFloat, _ maxY: CGFloat) -> Bool {
            point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
        }
        let maxX = originX + width
        if !bubbles.isEmpty {
            for index in bubbles.indices {
                let start = originX + bubblesX + CGFloat(index) * (bubbleSize + IslandMath.bubbleSpacing)
                if inside(start, start + bubbleSize, top, topOffset + bubbleSize) { return true }
            }
        }
        guard expanded else { return inside(originX, maxX, top, topOffset + height) }
        let bottom = openHeight > 0 ? topOffset + openHeight : IslandWindowController.panelSize.height
        if neckLeading > 0 || neckTrailing > 0 {
            return inside(originX + neckLeading, maxX - neckTrailing, top, topOffset + neckHeight)
                || inside(originX, maxX, topOffset + neckHeight, bottom)
        }
        return inside(originX, maxX, top, bottom)
    }

    /// Whether the pointer is at menu bar height, over the icons or menus beside the free space.
    func isPastFreeSpace(screenPoint point: CGPoint) -> Bool {
        guard avoids, point.y >= screenMaxY - barHeight else { return false }
        let x = point.x - windowMinX
        return x < freeMinX || x > freeMaxX
    }
}
