import SwiftUI

/// The one place that decides how Pocketknife's own surfaces (tiles, cards, toasts) look:
/// real Liquid Glass on macOS 26+, or the classic flat style on older macOS / "Solid".
/// Glass automatically follows the system's Liquid Glass slider and Reduce Transparency.
@MainActor
struct PKSurface: ViewModifier {
    var cornerRadius: CGFloat
    /// Colors the surface, e.g. the accent for a tool that's switched on.
    var tint: Color?
    /// Extra highlight, e.g. while hovering.
    var highlighted: Bool
    /// Floating surfaces (toasts, overlays) sit over arbitrary content and need a backdrop.
    var floating: Bool
    /// Panels full of text (System, Battery, Keep Awake cards). They sit on the popover's own glass,
    /// and glass on glass gets hard to read, so panels use a frosted material instead.
    var panel: Bool

    @Environment(\.colorScheme) private var scheme

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if panel {
            panelBody(content, shape: shape)
        } else if #available(macOS 26.0, *) {
            if Appearance.shared.usesGlass {
                content
                    .overlay {
                        if highlighted {
                            shape.fill(Color.primary.opacity(0.06)).allowsHitTesting(false)
                        }
                    }
                    .glassEffect(glass, in: shape)
            } else {
                solid(content, shape: shape)
            }
        } else {
            solid(content, shape: shape)
        }
    }

    @available(macOS 26.0, *)
    private var glass: Glass {
        if let tint {
            return Glass.regular.tint(tint.opacity(0.35))
        }
        return .regular
    }

    /// Same card look as `PKCard`, so tool panels and stat cards match.
    @ViewBuilder
    private func panelBody(_ content: Content, shape: RoundedRectangle) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(PanelChrome.cardFill(scheme))
                    if let tint { shape.fill(tint.opacity(0.14)) }
                }
            }
            .overlay(shape.strokeBorder(PanelChrome.border(scheme), lineWidth: 0.7))
    }

    @ViewBuilder
    private func solid(_ content: Content, shape: RoundedRectangle) -> some View {
        if floating {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08)))
        } else {
            content
                .background(solidFill, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.05)))
        }
    }

    private var solidFill: Color {
        if let tint { return tint.opacity(0.18) }
        return Color.primary.opacity(highlighted ? 0.10 : 0.05)
    }
}

public extension View {
    /// Pocketknife surface: Liquid Glass when available and enabled, otherwise flat.
    func pkSurface(cornerRadius: CGFloat = 16, tint: Color? = nil, highlighted: Bool = false, floating: Bool = false, panel: Bool = false) -> some View {
        modifier(PKSurface(cornerRadius: cornerRadius, tint: tint, highlighted: highlighted, floating: floating, panel: panel))
    }

    /// Applies the user's accent color to everything inside (buttons, toggles, icons).
    func pkAccent() -> some View {
        tint(Appearance.shared.accentColor)
    }
}

/// Groups nearby glass shapes so they render and blend together (GlassEffectContainer on macOS 26+).
@MainActor
public struct PKGlassGroup<Content: View>: View {
    public var spacing: CGFloat
    public let content: Content

    public init(spacing: CGFloat = 8, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        if #available(macOS 26.0, *) {
            if Appearance.shared.usesGlass {
                GlassEffectContainer(spacing: spacing) { content }
            } else {
                content
            }
        } else {
            content
        }
    }
}
