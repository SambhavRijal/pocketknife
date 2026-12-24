import SwiftUI

/// Everything live right now, with questions waiting for an answer on top.
struct ActivitiesPanel: View {
    private var center: IslandCenter { .shared }
    @State private var answered: AnsweredAsk?
    @State private var askIsLong = false

    var body: some View {
        let items = center.listed.filter { !AskStack.covers($0) }
        let showsAsk = AskStack.isNeeded(answered)

        VStack(alignment: .leading, spacing: IslandTheme.spaceS) {
            if showsAsk { AskStack(answered: $answered, isLong: $askIsLong) }
            if items.isEmpty {
                if !showsAsk {
                    IslandEmptyState(title: "All quiet", detail: "Timers, downloads and messages show up here.",
                                     symbol: "moon.zzz.fill", action: startTimer)
                }
            } else if !(showsAsk && askIsLong) {
                FittedScroll(maxHeight: showsAsk ? 108 : IslandTheme.panelMaxHeight + 20) {
                    VStack(spacing: IslandTheme.rowSpacing) {
                        ForEach(items) { ActivityCard(activity: $0).transition(IslandTheme.itemTransition) }
                    }
                }
            }
        }
        .animation(IslandTheme.shift, value: items.map(\.id))
        .animation(IslandTheme.shift, value: showsAsk)
    }

    private var startTimer: IslandEmptyState.Action? {
        guard center.availablePanels.contains(.timers) else { return nil }
        return IslandEmptyState.Action(title: "Start a timer", symbol: "timer") {
            withAnimation(IslandTheme.shift) { IslandCenter.shared.choosePanel(.timers) }
        }
    }
}

/// One activity with its buttons. Also shown above another tab when its buttons were what you
/// were reaching for.
struct ActivityCard: View {
    let activity: IslandActivity

    var body: some View {
        VStack(alignment: .leading, spacing: IslandTheme.spaceS) {
            HStack(spacing: 12) {
                GlyphView(glyph: activity.leading)
                    .frame(width: IslandTheme.rowIcon, height: IslandTheme.rowIcon)
                    .background(Circle().fill(IslandTheme.surface))
                    .accessibilityHidden(true)
                words
                Spacer(minLength: 6)
                time
                IslandIconButton(symbol: "xmark", size: 10, help: "Dismiss", tint: IslandTheme.inkSoft,
                                 fill: IslandTheme.surfaceHover) {
                    IslandCenter.shared.end(id: activity.id)
                }
            }
            // Buttons get their own line, so the title is never squeezed.
            if !activity.actions.isEmpty { actions }
        }
        .padding(12)
        .frame(minHeight: IslandTheme.rowHeight)
        .islandCard()
    }

    /// A timer's own row says how long is left.
    @ViewBuilder
    private var time: some View {
        if activity.kind == .timer {
            GlyphView(glyph: activity.trailing).fixedSize()
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(activity.title)
                .font(IslandTheme.font(.body))
                .lineLimit(1)
            if let subtitle = activity.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(IslandTheme.font(.detail))
                    .foregroundStyle(IslandTheme.inkSoft)
                    .lineLimit(2)
            }
        }
        .help([activity.title, activity.subtitle ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"))
        .accessibilityElement(children: .combine)
    }

    private var actions: some View {
        IslandWrap(spacing: 6) {
            ForEach(activity.actions) { action in
                IslandChip(title: action.title, symbol: action.symbol, prominent: action.isProminent) {
                    action.run()
                }
            }
        }
        .padding(.leading, IslandTheme.rowIcon + 12)
    }
}
