import SwiftUI

/// A scratchpad that lives in the notch: jot something down without opening an app. Kept
/// between launches.
struct NotesPanel: View {
    @AppStorage("island.notes") private var text = ""
    @FocusState private var focused: Bool

    private var words: Int { text.split(whereSeparator: \.isWhitespace).count }

    var body: some View {
        VStack(alignment: .leading, spacing: IslandTheme.spaceM) {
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
            .frame(height: 164)
            // The last line fades out instead of being cut through.
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 14)
                }
            }
            .padding([.horizontal, .top], 12)
            .padding(.bottom, 6)
            .background(RoundedRectangle(cornerRadius: IslandTheme.cardRadius, style: .continuous).fill(Color.white.opacity(0.07)))

            if !text.isEmpty {
                // Without the count, then with symbols only, where there's little room.
                ViewThatFits(in: .horizontal) {
                    footer(showsCount: true, showsNames: true)
                    footer(showsCount: false, showsNames: true)
                    footer(showsCount: false, showsNames: false)
                }
                .transition(IslandTheme.itemTransition)
            }
        }
        .animation(IslandTheme.shift, value: text.isEmpty)
        .islandTyping()
        .onAppear { focused = true }
        .onChange(of: IslandCenter.shared.isEngaged) { _, engaged in if engaged { focused = true } }
    }

    private func footer(showsCount: Bool, showsNames: Bool) -> some View {
        HStack(spacing: 8) {
            if showsCount {
                Text("\(words) word\(words == 1 ? "" : "s")")
                    .font(IslandTheme.font(.caption))
                    .foregroundStyle(IslandTheme.inkFaint)
                    .lineLimit(1)
                    .fixedSize()
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 0)
            button("Copy", "doc.on.doc", showsNames) { ClipboardSource.shared.copy(text) }
            button("Tidy up", "sparkle", showsNames) {
                ClaudeChat.shared.ask("Turn these rough notes into clean, organised notes. Keep every fact:\n\n\(text)")
            }
            button("Clear", "trash", showsNames) { text = "" }
        }
    }

    @ViewBuilder
    private func button(_ title: String, _ symbol: String, _ showsName: Bool, action: @escaping @MainActor () -> Void) -> some View {
        if showsName {
            IslandChip(title: title, symbol: symbol, action: action)
        } else {
            IslandIconButton(symbol: symbol, help: title, fill: IslandTheme.surfaceHover, action: action)
        }
    }
}
