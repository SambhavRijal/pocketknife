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
                    .scrollIndicators(.never)
                    .focused($focused)
            }
            .frame(height: 124)
            // The last line fades out instead of being cut through.
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 14)
                }
            }
            .padding([.horizontal, .top], 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.07)))

            if !text.isEmpty {
                HStack(spacing: 6) {
                    Text("\(words) word\(words == 1 ? "" : "s")")
                        .font(IslandTheme.font(.caption))
                        .foregroundStyle(IslandTheme.inkFaint)
                        .contentTransition(.numericText())
                    Spacer(minLength: 0)
                    IslandChip(title: "Copy", symbol: "doc.on.doc") { ClipboardSource.shared.copy(text) }
                    IslandChip(title: "Tidy up", symbol: "sparkle") {
                        ClaudeChat.shared.ask("Turn these rough notes into clean, organised notes. Keep every fact:\n\n\(text)")
                    }
                    IslandChip(title: "Clear", symbol: "trash") { text = "" }
                }
                .transition(IslandTheme.itemTransition)
            }
        }
        .animation(IslandTheme.shift, value: text.isEmpty)
        .islandTyping()
        .onAppear { focused = true }
        .onChange(of: IslandCenter.shared.isEngaged) { _, engaged in if engaged { focused = true } }
    }
}
