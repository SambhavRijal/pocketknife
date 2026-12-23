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
    var padding: CGFloat = 10
    let action: @MainActor () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).symbolRenderingMode(.monochrome) }
                Text(title).lineLimit(1)
            }
            .font(IslandTheme.font(.label))
            .fixedSize()
            .padding(.horizontal, padding)
            .frame(minHeight: IslandTheme.button)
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
    var size: CGFloat = 12
    var help: String = ""
    /// The clickable square; never under `IslandTheme.button`.
    var box: CGFloat = IslandTheme.button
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
                .frame(width: max(IslandTheme.button, box), height: max(IslandTheme.button, box))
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
            .font(IslandTheme.icon(12))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(tint)
            .frame(width: IslandTheme.rowIcon, height: IslandTheme.rowIcon)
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
            .padding(.vertical, 6)
            .frame(minHeight: 28)
            .islandCard(IslandTheme.surfaceHover, radius: 14)
    }
}

/// Lays things out left to right and starts a new line when the next one wouldn't fit, so nothing is
/// cut off at the edge.
struct IslandWrap: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.width).max() ?? 0,
                      height: rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.items {
                let size = size(of: subviews[index], width: bounds.width)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                                      proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func size(of view: LayoutSubview, width: CGFloat) -> CGSize {
        let ideal = view.sizeThatFits(.unspecified)
        return ideal.width <= width ? ideal : view.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    private func rows(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        for index in subviews.indices {
            let size = size(of: subviews[index], width: width)
            // Half a point of slack: the width comes back rounded.
            if var last = rows.last, last.width + spacing + size.width <= width + 0.5 {
                last.items.append(index)
                last.width += spacing + size.width
                last.height = max(last.height, size.height)
                rows[rows.count - 1] = last
            } else {
                rows.append(Row(items: [index], width: size.width, height: size.height))
            }
        }
        return rows
    }
}

/// As tall as its content, and scrolls once that's more than `maxHeight`.
struct FittedScroll<Content: View>: View {
    let maxHeight: CGFloat
    var showsIndicators = false
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat?
    @State private var isAtEnd = true
    @Namespace private var space

    var body: some View {
        ScrollView(.vertical, showsIndicators: showsIndicators) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    contentHeight = height
                }
                .onGeometryChange(for: Bool.self) { [space, maxHeight] proxy in
                    proxy.frame(in: .named(space)).maxY <= maxHeight + 4
                } action: { atEnd in
                    isAtEnd = atEnd
                }
        }
        .coordinateSpace(.named(space))
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.top)
        .frame(height: min(contentHeight ?? maxHeight, maxHeight))
        // Fades out while there's more below, instead of cutting a row in half.
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .black.opacity(isAtEnd ? 1 : 0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 18)
            }
        }
        .animation(IslandTheme.hover, value: isAtEnd)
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

    /// Beside the text, the button would squeeze it into a thin column.
    private var isNarrow: Bool { IslandTheme.isNarrow }

    @ViewBuilder
    private var button: some View {
        if let action { IslandChip(title: action.title, symbol: action.symbol, action: action.run) }
    }

    var body: some View {
        HStack(spacing: IslandTheme.spaceM) {
            if IslandSettings.shared.config.companion {
                CompanionView(mood: .idle, size: 32, still: true)
            } else {
                Image(systemName: symbol)
                    .font(IslandTheme.icon(20))
                    .foregroundStyle(IslandTheme.inkSoft)
                    .frame(width: 32, height: 32)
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
                if isNarrow { button.padding(.top, 6) }
            }
            .accessibilityElement(children: isNarrow ? .contain : .combine)
            Spacer(minLength: IslandTheme.spaceS)
            if !isNarrow { button }
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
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
