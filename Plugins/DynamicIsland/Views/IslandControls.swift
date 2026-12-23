import AppKit
import SwiftUI

// The buttons, cards and empty states every panel shares.

/// Buttons in the island give a little under the pointer. No scaling with Reduce Motion.
struct IslandPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !IslandTheme.reduceMotion ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(IslandTheme.press, value: configuration.isPressed)
    }
}

/// A capsule button with a title. The prominent one is warm white with black text.
struct IslandChip: View {
    let title: String
    var symbol: String?
    var prominent = false
    let action: @MainActor () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).symbolRenderingMode(.hierarchical) }
                Text(title).lineLimit(1)
            }
            .font(IslandTheme.font(.label))
            .fixedSize()
            .padding(.horizontal, IslandTheme.spaceM)
            .frame(minHeight: 30)
            .background(Capsule().fill(fill))
            .foregroundStyle(prominent ? Color.black : IslandTheme.ink)
            .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { hovering = $0 }
        .animation(IslandTheme.hover, value: hovering)
    }

    private var fill: Color {
        if prominent { return IslandTheme.ink.opacity(hovering ? 0.88 : 1) }
        return hovering ? IslandTheme.surfacePress : IslandTheme.surfaceHover
    }
}

/// A round button with only a symbol. `help` is its tooltip and its VoiceOver name.
struct IslandIconButton: View {
    let symbol: String
    var size: CGFloat = 14
    var help: String = ""
    /// The clickable square; never under 30.
    var box: CGFloat = 30
    var tint: Color = IslandTheme.ink
    /// Colour of the circle behind it; nil = only on hover.
    var fill: Color?
    let action: @MainActor () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(IslandTheme.icon(size))
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: max(30, box), height: max(30, box))
                .background(Circle().fill(background))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(IslandTheme.hover, value: hovering)
        .help(help)
        .accessibilityLabel(help)
    }

    private var background: Color {
        if let fill { return fill.opacity(hovering ? 0.85 : 1) }
        return hovering ? IslandTheme.surface : .clear
    }
}

/// A symbol in a tinted circle, at the start of a row.
struct IslandRowIcon: View {
    let symbol: String
    let tint: Color

    var body: some View {
        Image(systemName: symbol)
            .font(IslandTheme.icon(14))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(tint)
            .frame(width: 30, height: 30)
            .background(Circle().fill(tint.opacity(0.18)))
            .accessibilityHidden(true)
    }
}

extension View {
    /// The background of a card or row. It gets an outline only with Increase Contrast on.
    func islandCard(_ fill: Color? = nil, radius: CGFloat = IslandTheme.cardRadius) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill ?? IslandTheme.surface))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(IslandTheme.ink.opacity(IslandTheme.highContrast ? 0.35 : 0), lineWidth: 1)
                .allowsHitTesting(false))
    }

    /// The look of a place to type.
    func islandField() -> some View {
        padding(.horizontal, IslandTheme.spaceM)
            .padding(.vertical, 7)
            .frame(minHeight: 32)
            .islandCard(IslandTheme.surfaceHover, radius: 16)
    }
}

/// As tall as its content, and scrolls once that's more than `maxHeight`.
struct FittedScroll<Content: View>: View {
    let maxHeight: CGFloat
    var showsIndicators = false
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat?

    var body: some View {
        ScrollView(.vertical, showsIndicators: showsIndicators) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    contentHeight = height
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(contentHeight ?? maxHeight, maxHeight))
    }
}

/// What an empty panel says: what belongs here, and at most one thing to do about it.
struct IslandEmptyState: View {
    struct Action {
        let title: String
        var symbol: String?
        let run: @MainActor () -> Void
    }

    let title: String
    let detail: String
    var symbol: String = "sparkles"
    var action: Action?

    var body: some View {
        HStack(spacing: IslandTheme.spaceM) {
            if IslandSettings.shared.config.companion {
                CompanionView(mood: .idle, size: 40, still: true)
            } else {
                Image(systemName: symbol)
                    .font(IslandTheme.icon(24))
                    .foregroundStyle(IslandTheme.inkSoft)
                    .frame(width: 40, height: 40)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(IslandTheme.font(.body))
                    .foregroundStyle(IslandTheme.ink)
                Text(detail)
                    .font(IslandTheme.font(.detail))
                    .foregroundStyle(IslandTheme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: IslandTheme.spaceS)
            if let action {
                IslandChip(title: action.title, symbol: action.symbol, action: action.run)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
    }
}

func formatClock(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

/// "just now", "4 min ago", "2 h ago".
func formatAge(since date: Date, now: Date) -> String {
    let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
    switch minutes {
    case 0: return "just now"
    case 1..<60: return "\(minutes) min ago"
    default: return "\(minutes / 60) h ago"
    }
}
