import AppKit
import SwiftUI
import PocketknifeKit

/// The ring itself: a backdrop (frosted disc, thin outline or nothing, per Settings ▸ Radial Menu),
/// up to eight round action buttons around the Pocketknife centre, and the pointed-at wedge lit.
/// Used both by the overlay at the cursor and by the preview in Settings.
struct RadialRingView: View {
    let slots: [RadialSlot]
    var highlighted: Int?
    /// Blur what's behind the window (the real overlay). The Settings preview uses a plain tint.
    var blursBehindWindow = false
    /// How far the buttons have travelled out from the centre, 0…1, while the ring opens.
    var spread: CGFloat = 1

    private let look = RadialAppearance.shared
    /// Where the wedge is, in slots clockwise from the top. Keeps counting past a full turn, so
    /// going from the last slot to the first moves one step instead of all the way back.
    @State private var wedgeTurn: Double = 0

    var body: some View {
        let g = RadialGeometry.self
        let floating = look.background == .none
        ZStack {
            switch look.background {
            case .disc:
                // Same material as macOS menus and popovers, in the system's light or dark look.
                if blursBehindWindow {
                    RadialBlurView(diameter: g.diameter)
                } else {
                    Circle().fill(.regularMaterial)
                }
                Circle()
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
            case .outline:
                Circle()
                    .strokeBorder(Color.white.opacity(0.55), lineWidth: 1.5)
                    .shadow(color: .black.opacity(0.35), radius: 1.5)
            case .none:
                EmptyView()
            }

            // A soft accent wash on the pointed-at wedge, like a menu's selection.
            // It glides from one action to the next.
            if look.showsWedge, !floating {
                RadialWedge(turn: wedgeTurn, count: slots.count, inner: g.wedgeInner, outer: g.wedgeOuter)
                    .fill(Color.accentColor.opacity(0.14))
                    .opacity(isPointing ? 1 : 0)
                    .animation(PKMotion.hover, value: isPointing)
            }

            ForEach(Array(slots.enumerated()), id: \.element.id) { index, slot in
                RadialSlotButton(slot: slot, isHighlighted: index == highlighted,
                                 diameter: g.buttonDiameter * CGFloat(look.buttonScale),
                                 style: look.buttonStyle,
                                 floating: floating,
                                 blursBehindWindow: blursBehindWindow)
                    .offset(offset(for: index))
            }

            if look.showsCenter {
                RadialCenterButton(floating: floating, blursBehindWindow: blursBehindWindow)
            }
        }
        .frame(width: g.diameter, height: g.diameter)
        .onChange(of: highlighted) { old, new in moveWedge(from: old, to: new) }
    }

    private var isPointing: Bool { highlighted.map { slots.indices.contains($0) } ?? false }

    private func offset(for index: Int) -> CGSize {
        let full = RadialGeometry.offset(for: index, count: slots.count)
        return CGSize(width: full.width * spread, height: full.height * spread)
    }

    private func moveWedge(from old: Int?, to new: Int?) {
        guard let new else { return }
        let count = Double(max(slots.count, 1))
        // The shorter way round.
        let step = (Double(new) - wedgeTurn).remainder(dividingBy: count)
        if old == nil {
            wedgeTurn += step // it fades in where the pointer is
        } else {
            withAnimation(PKMotion.shift) { wedgeTurn += step }
        }
    }
}

/// One round action button on the ring, drawn in the chosen style. While pointed at it
/// fills (accent colour for Monochrome, the action's colour otherwise) and grows a little.
struct RadialSlotButton: View {
    let slot: RadialSlot
    var isHighlighted: Bool
    var diameter: CGFloat = RadialGeometry.buttonDiameter
    var style: RadialButtonStyle = .monochrome
    /// No disc behind the ring: the button brings its own frosted backdrop and shadow.
    var floating = false
    var blursBehindWindow = false

    var body: some View {
        let color = slot.displayColor
        ZStack {
            if floating {
                RadialFloatingBackdrop(diameter: diameter, blursBehindWindow: blursBehindWindow)
            }
            Circle()
                .fill(fill(color))
            if isHighlighted && style != .monochrome {
                Circle()
                    .strokeBorder(Color.white.opacity(0.85), lineWidth: 2)
            }
            Image(systemName: slot.displaySymbol)
                // Media symbols are much wider than the rest at the same point size.
                .font(.system(size: diameter * (slot.kind == .media ? 0.31 : 0.36), weight: .medium))
                .foregroundStyle(iconColor(color))
        }
        .frame(width: diameter, height: diameter)
        .scaleEffect(isHighlighted && !PKMotion.reduceMotion ? 1.08 : 1)
        .animation(PKMotion.press, value: isHighlighted)
        .accessibilityLabel(slot.title)
    }

    private func fill(_ color: Color) -> AnyShapeStyle {
        if isHighlighted {
            return style == .monochrome ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(color.gradient)
        }
        switch style {
        case .monochrome: return AnyShapeStyle(Color.primary.opacity(floating ? 0.04 : 0.07))
        case .tinted: return AnyShapeStyle(color.opacity(0.2))
        case .solid: return AnyShapeStyle(color.gradient)
        }
    }

    private func iconColor(_ color: Color) -> Color {
        if isHighlighted { return .white }
        switch style {
        case .monochrome: return Color.primary.opacity(0.85)
        case .tinted: return color
        case .solid: return .white
        }
    }
}

/// A frosted circle with a soft drop shadow, for buttons floating with no disc behind them.
struct RadialFloatingBackdrop: View {
    let diameter: CGFloat
    var blursBehindWindow = false

    var body: some View {
        ZStack {
            // A shadow on the blur view itself doesn't render well, so draw one underneath.
            Circle()
                .fill(Color.black.opacity(0.22))
                .blur(radius: 4)
                .offset(y: 2)
            if blursBehindWindow {
                RadialBlurView(diameter: diameter)
            } else {
                Circle().fill(.regularMaterial)
            }
            Circle()
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
        }
        .frame(width: diameter, height: diameter)
    }
}

/// The centre "cancel" spot with the Pocketknife menu bar icon.
struct RadialCenterButton: View {
    var floating = false
    var blursBehindWindow = false

    var body: some View {
        ZStack {
            if floating {
                RadialFloatingBackdrop(diameter: RadialGeometry.centerDiameter, blursBehindWindow: blursBehindWindow)
            }
            Circle()
                .fill(Color.primary.opacity(0.05))
            Circle()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            Image("MenuBarIcon")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 17, height: 17)
                .foregroundStyle(.secondary)
        }
        .frame(width: RadialGeometry.centerDiameter, height: RadialGeometry.centerDiameter)
        .accessibilityLabel("Cancel")
    }
}

/// An annular sector: one slot's wedge between two radii.
struct RadialWedge: Shape {
    /// The slot it covers, clockwise from the top. In between two slots while it glides.
    var turn: Double
    let count: Int
    let inner: CGFloat
    let outer: CGFloat

    var animatableData: Double {
        get { turn }
        set { turn = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let mid = -Double.pi / 2 + turn * RadialGeometry.step(count: count)
        let half = RadialGeometry.step(count: count) / 2
        let start = Angle(radians: mid - half)
        let end = Angle(radians: mid + half)
        var path = Path()
        path.addArc(center: center, radius: outer, startAngle: start, endAngle: end, clockwise: false)
        path.addArc(center: center, radius: inner, startAngle: end, endAngle: start, clockwise: true)
        path.closeSubpath()
        return path
    }
}

/// Thin lines on the borders between wedges.
struct RadialSeparators: Shape {
    let count: Int
    let inner: CGFloat
    let outer: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let half = RadialGeometry.step(count: count) / 2
        var path = Path()
        for index in 0..<count {
            let a = RadialGeometry.angle(for: index, count: count) - half
            let dx = CGFloat(cos(a)), dy = CGFloat(sin(a))
            path.move(to: CGPoint(x: center.x + inner * dx, y: center.y + inner * dy))
            path.addLine(to: CGPoint(x: center.x + outer * dx, y: center.y + outer * dy))
        }
        return path
    }
}

/// Real behind-window blur, masked to a circle (SwiftUI materials can't blur other apps).
struct RadialBlurView: NSViewRepresentable {
    let diameter: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        view.maskImage = Self.circleMask(diameter: diameter)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}

    private static func circleMask(diameter: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
    }
}

/// What the overlay window shows: the ring springing in from the cursor, plus a
/// label with the pointed-at action's name under it.
struct RadialMenuOverlayView: View {
    let slots: [RadialSlot]
    let controller: RadialMenuController

    @State private var appeared = false
    private let look = RadialAppearance.shared

    var body: some View {
        let g = RadialGeometry.self
        let highlighted = controller.highlightedIndex
        ZStack {
            // Soft shadow under the disc (a shadow on the blur view itself doesn't render well).
            if look.background == .disc {
                Circle()
                    .fill(Color.black.opacity(0.18))
                    .frame(width: g.diameter, height: g.diameter)
                    .blur(radius: 12)
                    .offset(y: 4)
                    .opacity(appeared ? 1 : 0)
            }

            RadialRingView(slots: slots, highlighted: highlighted, blursBehindWindow: true,
                           spread: appeared || PKMotion.reduceMotion ? 1 : 0.55)
                .scaleEffect(appeared || PKMotion.reduceMotion ? 1 : 0.88)
                .opacity(appeared ? 1 : 0)

            if look.showsLabel, let highlighted, slots.indices.contains(highlighted) {
                Text(slots[highlighted].title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
                    .offset(y: controller.labelIsAbove ? -g.labelOffset : g.labelOffset)
                    .transition(PKMotion.swapTransition)
                    .id(slots[highlighted].id)
            }
        }
        .frame(width: g.panelSize, height: g.panelSize)
        .animation(PKMotion.swap, value: highlighted)
        .onAppear {
            withAnimation(PKMotion.open) { appeared = true }
        }
        .onChange(of: controller.isOpen) { _, isOpen in
            if !isOpen { withAnimation(PKMotion.close) { appeared = false } }
        }
    }
}
