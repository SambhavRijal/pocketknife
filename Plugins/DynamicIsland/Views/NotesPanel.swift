import SwiftUI

/// A scratchpad that lives in the notch: jot something down without opening an app. Kept
/// between launches.
struct NotesPanel: View {
    @AppStorage("island.notes") private var text = ""
    @FocusState private var focused: Bool

    private var words: Int { text.split(whereSeparator: \.isWhitespace).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Jot something down…")
                        .font(IslandTheme.font(.detail))
                        .foregroundStyle(IslandTheme.inkFaint)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $text)
                    .font(IslandTheme.font(.detail))
                    .scrollContentBackground(.hidden)
                    .focused($focused)
            }
            .frame(height: 140)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.07)))

            HStack(spacing: 6) {
                Text("\(words) word\(words == 1 ? "" : "s")")
                    .font(IslandTheme.font(.caption))
                    .foregroundStyle(IslandTheme.inkFaint)
                Spacer(minLength: 0)
                if !text.isEmpty {
                    IslandChip(title: "Copy", symbol: "doc.on.doc") { ClipboardSource.shared.copy(text) }
                    IslandChip(title: "Tidy up", symbol: "sparkle") {
                        ClaudeChat.shared.ask("Turn these rough notes into clean, organised notes. Keep every fact:\n\n\(text)")
                    }
                    IslandChip(title: "Clear", symbol: "trash") { text = "" }
                }
            }
        }
        .islandTyping()
        .onAppear { focused = true }
        .onChange(of: IslandCenter.shared.isEngaged) { _, engaged in if engaged { focused = true } }
    }
}
