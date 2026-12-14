import SwiftUI

/// Fills and borders for the panel's small cards (tab bar, footer buttons, header chips).
public enum PanelChrome {
    public static func cardFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.55)
    }

    public static func border(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }

    public static func activeFill(_ scheme: ColorScheme) -> Color {
        Color.accentColor.opacity(scheme == .dark ? 0.20 : 0.13)
    }
}

private struct PanelCard: ViewModifier {
    var cornerRadius: CGFloat
    var fill: Color?
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(shape.fill(fill ?? PanelChrome.cardFill(scheme)))
            .overlay(shape.strokeBorder(PanelChrome.border(scheme), lineWidth: 0.7))
    }
}

public extension View {
    func panelCard(cornerRadius: CGFloat = 12, fill: Color? = nil) -> some View {
        modifier(PanelCard(cornerRadius: cornerRadius, fill: fill))
    }
}
