import Accessibility
import SwiftUI

/// The moment after an answer: what was asked and what you said.
struct AnsweredAsk: Equatable {
    let id: String
    let title: String
    let choice: String
}

/// The questions waiting for an answer, one card at a time, and a short note after each answer.
struct AskStack: View {
    @Binding var answered: AnsweredAsk?
    /// The card needs the panel to itself.
    @Binding var isLong: Bool
    @State private var shownID: String?

    /// The question's own activity: the card replaces its row.
    static func covers(_ activity: IslandActivity) -> Bool { activity.id == "ask" }

    static func isNeeded(_ answered: AnsweredAsk?) -> Bool {
        answered != nil || !AskSource.shared.pending.isEmpty
    }

    var body: some View {
        let pending = AskSource.shared.pending
        let index = pending.firstIndex { $0.id == shownID } ?? 0
        let current = pending.indices.contains(index) ? pending[index] : nil

        VStack(alignment: .leading, spacing: IslandTheme.spaceS) {
            if let current {
                AskCard(request: current, position: index, count: pending.count) { step in
                    let next = index + step
                    if pending.indices.contains(next) { shownID = pending[next].id }
                } onAnswered: { choice in
                    answered = AnsweredAsk(id: current.id, title: current.title, choice: choice.title)
                }
                .id(current.id)
                // The old card goes at once: a fading one could still be clicked.
                .transition(.identity)
            }
            // Below the card, so it never pushes the buttons.
            if let answered { note(answered) }
        }
        .onAppear { isLong = current?.isLong ?? false }
        .onChange(of: current?.id) { _, _ in isLong = current?.isLong ?? false }
        .task(id: answered) {
            guard answered != nil else { return }
            try? await Task.sleep(for: .seconds(1.8))
            if !Task.isCancelled { answered = nil }
        }
    }

    private func note(_ answered: AnsweredAsk) -> some View {
        HStack(spacing: IslandTheme.spaceS) {
            Image(systemName: "checkmark.circle.fill")
                .font(IslandTheme.icon(14))
                .foregroundStyle(IslandTheme.live)
            Text("You answered: \(answered.choice)")
                .font(IslandTheme.font(.detail))
                .foregroundStyle(IslandTheme.inkSoft)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        .islandCard()
        .accessibilityElement(children: .combine)
    }
}

/// One question with all of its text. Allow and Deny look exactly the same, no key presses either of
/// them, and nothing can be pressed until the buttons have held still for a moment.
struct AskCard: View {
    let request: AskRequest
    var position = 0
    var count = 1
    var onPage: @MainActor (Int) -> Void = { _ in }
    var onAnswered: @MainActor (AskChoice) -> Void = { _ in }

    @State private var isReady = false
    /// Where the buttons are; every move starts the wait again.
    @State private var place = CGRect.zero
    /// Clicks that came too soon; each one starts the wait again.
    @State private var earlyClicks = 0

    private struct Wait: Equatable {
        let place: CGRect
        let earlyClicks: Int
    }

    private var isPermission: Bool { request.choices.contains(where: \.isAllow) }

    var body: some View {
        VStack(alignment: .leading, spacing: IslandTheme.spaceS) {
            header
            FittedScroll(maxHeight: request.isLong ? 170 : 110, showsIndicators: true) {
                VStack(alignment: .leading, spacing: IslandTheme.spaceS) {
                    Text(request.title)
                        .font(IslandTheme.font(.body))
                        .foregroundStyle(IslandTheme.ink)
                    if let detail = request.detail {
                        Text(verbatim: detail)
                            .font(IslandTheme.font(isPermission ? .code : .detail))
                            .foregroundStyle(isPermission ? IslandTheme.ink : IslandTheme.inkSoft)
                            .padding(isPermission ? 10 : 0)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .islandCard(isPermission ? nil : Color.clear, radius: IslandTheme.innerRadius)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let warning = request.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(IslandTheme.font(.caption))
                    .foregroundStyle(IslandTheme.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
            buttons
                .disabled(!isReady)
                .overlay {
                    if !isReady {
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture { earlyClicks += 1 }
                            .accessibilityHidden(true)
                    }
                }
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { frame in
                    guard frame != place else { return }
                    isReady = false
                    place = frame
                }
        }
        .padding(IslandTheme.spaceM)
        .islandCard()
        .overlay(RoundedRectangle(cornerRadius: IslandTheme.cardRadius, style: .continuous)
            .strokeBorder(IslandTheme.attention.opacity(0.45), lineWidth: 1)
            .allowsHitTesting(false))
        .task(id: Wait(place: place, earlyClicks: earlyClicks)) {
            isReady = false
            // Longer when this card just took another one's place, so there's time to see it's new.
            let isReplacement = AskSource.shared.lastRemoval.timeIntervalSinceNow > -1.5
            try? await Task.sleep(for: .milliseconds(isReplacement ? 1500 : 600))
            if !Task.isCancelled { isReady = true }
        }
        .onAppear {
            AccessibilityNotification.Announcement("\(request.agent) asks: \(request.title)").post()
        }
    }

    private var header: some View {
        HStack(spacing: IslandTheme.spaceS) {
            Image(systemName: "hand.raised.fill")
                .font(IslandTheme.icon(13))
                .foregroundStyle(IslandTheme.attention)
                .accessibilityHidden(true)
            Text([request.agent, request.project].compactMap { $0 }.joined(separator: " in "))
                .font(IslandTheme.font(.caption))
                .foregroundStyle(IslandTheme.inkSoft)
                .lineLimit(1)
            Spacer(minLength: 0)
            if count > 1 {
                IslandIconButton(symbol: "chevron.left", size: 11, help: "Previous question") { onPage(-1) }
                    .disabled(position == 0)
                    .opacity(position == 0 ? 0.35 : 1)
                Text("\(position + 1) of \(count)")
                    .font(IslandTheme.font(.caption).monospacedDigit())
                    .foregroundStyle(IslandTheme.inkSoft)
                IslandIconButton(symbol: "chevron.right", size: 11, help: "Next question") { onPage(1) }
                    .disabled(position >= count - 1)
                    .opacity(position >= count - 1 ? 0.35 : 1)
            }
        }
        .frame(minHeight: 30)
    }

    @ViewBuilder
    private var buttons: some View {
        // The parser always puts "Answer in Claude's window" last.
        let answers = request.choices.dropLast()
        VStack(spacing: 6) {
            if isPermission {
                HStack(spacing: IslandTheme.spaceS) {
                    ForEach(answers) { choice in AskButton(choice: choice) { press(choice) } }
                }
            } else {
                FittedScroll(maxHeight: 132, showsIndicators: true) {
                    VStack(spacing: 6) {
                        ForEach(answers) { choice in AskButton(choice: choice) { press(choice) } }
                    }
                }
            }
            if let leave = request.choices.last {
                Button(leave.title) { press(leave) }
                    .buttonStyle(IslandPressStyle())
                    .font(IslandTheme.font(.caption))
                    .foregroundStyle(IslandTheme.inkSoft)
                    .frame(maxWidth: .infinity, minHeight: 24)
            }
        }
    }

    private func press(_ choice: AskChoice) {
        guard isReady else { return }
        AskSource.shared.answer(request, with: choice)
        // The source has its own checks; only say it's answered when it is.
        guard !AskSource.shared.pending.contains(request) else { return }
        isReady = false
        onAnswered(choice)
    }
}

/// One look for every answer, so none of them invites a habit.
private struct AskButton: View {
    let choice: AskChoice
    let action: @MainActor () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(choice.title)
                .font(IslandTheme.font(.label))
                .foregroundStyle(IslandTheme.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, IslandTheme.spaceM)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .fill(hovering ? IslandTheme.surfacePress : IslandTheme.surfaceHover))
                .contentShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        }
        .buttonStyle(IslandPressStyle())
        .opacity(isEnabled ? 1 : 0.5)
        .onHover { hovering = $0 }
        .animation(IslandTheme.hover, value: hovering)
    }
}
