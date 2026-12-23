import SwiftUI

/// The island's outline. In notch mode the top corners curve outwards into the screen edge,
/// like the hardware notch's "shoulders", and the bottom corners are rounded. In pill mode it's
/// a rounded rectangle.
///
/// Open in a menu bar it has two widths: a neck as wide as the closed island at menu bar height,
/// and the body below. Both are one path, so the clip, the shadow and the click area all leave the
/// icons beside the neck alone. Every size animates, so the shape morphs instead of cross-fading.
struct IslandShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var isPill: Bool
    /// How far the neck is set in from the body on each side; 0 = no neck.
    var neckLeading: CGFloat = 0
    var neckTrailing: CGFloat = 0
    var neckHeight: CGFloat = 0
    /// Inward curve where the neck meets the body.
    var joint: CGFloat = 10
    /// The body's own top corners.
    var bodyTopRadius: CGFloat = 22
    /// Extra click area above the shape, up to the screen's edge. Never drawn.
    var topSlop: CGFloat = 0

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>,
                                       AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get {
            AnimatablePair(AnimatablePair(topRadius, bottomRadius),
                           AnimatablePair(neckHeight, AnimatablePair(neckLeading, neckTrailing)))
        }
        set {
            topRadius = newValue.first.first
            bottomRadius = newValue.first.second
            neckHeight = newValue.second.first
            neckLeading = newValue.second.second.first
            neckTrailing = newValue.second.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path: Path
        let left = max(0, neckLeading), right = max(0, neckTrailing)
        if left < 0.5 && right < 0.5 {
            path = plain(rect)
        } else if rect.height <= neckHeight + 1 {
            // Not unfolded yet: only the neck exists.
            path = plain(CGRect(x: rect.minX + left, y: rect.minY,
                                width: max(0, rect.width - left - right), height: rect.height))
        } else {
            path = necked(rect, left: left, right: right)
        }
        if topSlop > 0 {
            path.addRect(CGRect(x: rect.minX, y: rect.minY - topSlop, width: rect.width, height: topSlop + 1))
        }
        return path
    }

    private func plain(_ rect: CGRect) -> Path {
        if isPill {
            return Path(roundedRect: rect, cornerRadius: max(0, min(bottomRadius, rect.height / 2, rect.width / 2)),
                        style: .continuous)
        }
        let t = max(0, min(topRadius, rect.width / 4))
        let b = max(0, min(bottomRadius, rect.height / 2, (rect.width - 2 * t) / 2))
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // Left shoulder, curving in from the screen edge.
        p.addQuadCurve(to: CGPoint(x: rect.minX + t, y: rect.minY + t),
                       control: CGPoint(x: rect.minX + t, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + t, y: rect.maxY - b))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t + b, y: rect.maxY),
                       control: CGPoint(x: rect.minX + t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t - b, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - t, y: rect.maxY - b),
                       control: CGPoint(x: rect.maxX - t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t, y: rect.minY + t))
        // Right shoulder.
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                       control: CGPoint(x: rect.maxX - t, y: rect.minY))
        p.closeSubpath()
        return p
    }

    private func necked(_ rect: CGRect, left: CGFloat, right: CGFloat) -> Path {
        let shoulder = isPill ? 0 : max(0, topRadius)
        let bodyMin = rect.minX + shoulder, bodyMax = rect.maxX - shoulder
        let neckMin = bodyMin + left, neckMax = max(bodyMin + left, bodyMax - right)
        let ledge = rect.minY + neckHeight
        func corners(_ overhang: CGFloat) -> IslandMath.Corners {
            IslandMath.corners(overhang: overhang, bodyWidth: bodyMax - bodyMin, bodyHeight: rect.maxY - ledge,
                               neckHeight: neckHeight, joint: joint, top: bodyTopRadius, bottom: bottomRadius)
        }
        let l = corners(left), r = corners(right)

        var p = Path()
        // The neck's top corners: shoulders beside a notch, rounded on a pill.
        let cap = min(neckHeight, neckMax - neckMin) / 2
        if isPill {
            p.move(to: CGPoint(x: neckMin + cap, y: rect.minY))
            p.addQuadCurve(to: CGPoint(x: neckMin, y: rect.minY + cap), control: CGPoint(x: neckMin, y: rect.minY))
        } else {
            p.move(to: CGPoint(x: neckMin - shoulder, y: rect.minY))
            p.addQuadCurve(to: CGPoint(x: neckMin, y: rect.minY + shoulder), control: CGPoint(x: neckMin, y: rect.minY))
        }
        // Down the left of the neck, out along the bottom of the menu bar, and round the body.
        p.addLine(to: CGPoint(x: neckMin, y: ledge - l.joint))
        p.addQuadCurve(to: CGPoint(x: neckMin - l.joint, y: ledge), control: CGPoint(x: neckMin, y: ledge))
        p.addLine(to: CGPoint(x: bodyMin + l.top, y: ledge))
        p.addQuadCurve(to: CGPoint(x: bodyMin, y: ledge + l.top), control: CGPoint(x: bodyMin, y: ledge))
        p.addLine(to: CGPoint(x: bodyMin, y: rect.maxY - l.bottom))
        p.addQuadCurve(to: CGPoint(x: bodyMin + l.bottom, y: rect.maxY), control: CGPoint(x: bodyMin, y: rect.maxY))
        p.addLine(to: CGPoint(x: bodyMax - r.bottom, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: bodyMax, y: rect.maxY - r.bottom), control: CGPoint(x: bodyMax, y: rect.maxY))
        p.addLine(to: CGPoint(x: bodyMax, y: ledge + r.top))
        p.addQuadCurve(to: CGPoint(x: bodyMax - r.top, y: ledge), control: CGPoint(x: bodyMax, y: ledge))
        p.addLine(to: CGPoint(x: neckMax + r.joint, y: ledge))
        p.addQuadCurve(to: CGPoint(x: neckMax, y: ledge - r.joint), control: CGPoint(x: neckMax, y: ledge))
        if isPill {
            p.addLine(to: CGPoint(x: neckMax, y: rect.minY + cap))
            p.addQuadCurve(to: CGPoint(x: neckMax - cap, y: rect.minY), control: CGPoint(x: neckMax, y: rect.minY))
        } else {
            p.addLine(to: CGPoint(x: neckMax, y: rect.minY + shoulder))
            p.addQuadCurve(to: CGPoint(x: neckMax + shoulder, y: rect.minY), control: CGPoint(x: neckMax, y: rect.minY))
        }
        p.closeSubpath()
        return p
    }
}
