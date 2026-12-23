import SwiftUI

extension View {
    /// For panels you type into: once you're really using the island, it takes the keyboard and
    /// stays open when the pointer leaves. Until then (you only brushed the notch) it does neither.
    func islandTyping(_ isTyping: Bool = true) -> some View {
        modifier(IslandTyping(isTyping: isTyping))
    }
}

private struct IslandTyping: ViewModifier {
    let isTyping: Bool

    func body(content: Content) -> some View {
        content
            .background {
                if isTyping, IslandCenter.shared.isEngaged { IslandTypingHold() }
            }
            .onExitCommand { IslandCenter.shared.collapse() }
    }
}

/// Present exactly as long as the hold lasts, so every raise has its release.
private struct IslandTypingHold: View {
    var body: some View {
        IslandKeyFocus()
            .onAppear { IslandCenter.shared.holdOpen += 1 }
            .onDisappear { IslandCenter.shared.holdOpen -= 1 }
    }
}
