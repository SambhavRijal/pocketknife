import SwiftUI

/// Capsule chip used for choices in the popover panels (selected = filled with the accent).
public struct ChipButtonStyle: ButtonStyle {
    public var isSelected: Bool
    public var isDestructive = false

    public init(isSelected: Bool, isDestructive: Bool = false) {
        self.isSelected = isSelected
        self.isDestructive = isDestructive
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: isSelected || isDestructive ? .semibold : .regular))
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .foregroundStyle(foreground)
            .background(background.opacity(configuration.isPressed ? 0.7 : 1), in: Capsule())
            .contentShape(Rectangle())
    }

    private var foreground: Color {
        if isSelected { return .white }
        if isDestructive { return .red }
        return .primary
    }

    private var background: Color {
        if isSelected { return Appearance.shared.accentColor }
        if isDestructive { return .red.opacity(0.14) }
        return .primary.opacity(0.08)
    }
}
