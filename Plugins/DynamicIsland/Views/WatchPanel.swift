import SwiftUI

/// Everything being watched, with live previews and what each one should tell you.
struct WatchPanel: View {
    private var source: WatchSource { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: IslandTheme.sectionSpacing) {
            if source.watchers.isEmpty {
                HStack(spacing: 12) {
                    IslandRowIcon(symbol: "eye.fill", tint: .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Watch any part of any window")
                            .font(IslandTheme.font(.label))
                        Text("A build log, a progress bar, a price, a chat. The island tells you when it changes.")
                            .font(IslandTheme.font(.caption))
                            .foregroundStyle(IslandTheme.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                FittedScroll(maxHeight: 250) {
                    VStack(spacing: 8) {
                        ForEach(source.watchers) { watcher in
                            WatcherRow(watcher: watcher).transition(IslandTheme.itemTransition)
                        }
                    }
                }
            }
            HStack {
                IslandChip(title: "Watch Part of a Window", symbol: "viewfinder", prominent: true) {
                    source.pickRegion()
                }
                Spacer(minLength: 0)
                if case .needsPermission(_) = source.status {
                    Text("Needs Screen Recording")
                        .font(IslandTheme.font(.caption))
                        .foregroundStyle(.orange)
                }
            }
        }
        .animation(IslandTheme.shift, value: source.watchers.map(\.id))
    }
}

private struct WatcherRow: View {
    let watcher: Watcher
    @State private var phrase = ""

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if let preview = watcher.preview {
                    Image(nsImage: preview).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color.white.opacity(0.08).overlay(ProgressView().controlSize(.small))
                }
            }
            .frame(width: 80, height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.orange.opacity(watcher.isMoving ? 0.8 : 0.25), lineWidth: 1))
            .animation(IslandTheme.swap, value: watcher.isMoving)

            VStack(alignment: .leading, spacing: 4) {
                Text(watcher.name)
                    .font(IslandTheme.font(.detail))
                    .lineLimit(1)
                Text("\(watcher.appName) · \(watcher.status)")
                    .font(IslandTheme.font(.caption))
                    .foregroundStyle(IslandTheme.inkSoft)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Menu {
                        ForEach(Watcher.Mode.allCases) { mode in
                            Button(mode.title) { WatchSource.shared.setMode(watcher.id, mode, phrase: phrase) }
                        }
                    } label: {
                        Text(watcher.mode.title)
                            .font(IslandTheme.font(.caption))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    if watcher.mode == .text {
                        TextField("word", text: $phrase)
                            .textFieldStyle(.plain)
                            .font(IslandTheme.font(.caption))
                            .frame(width: 80)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.1)))
                            .onSubmit { WatchSource.shared.setMode(watcher.id, .text, phrase: phrase) }
                    }
                }
            }
            Spacer(minLength: 0)
            VStack(spacing: 2) {
                IslandIconButton(symbol: "macwindow", size: 11, help: "Show the window") { WatchSource.shared.reveal(watcher) }
                IslandIconButton(symbol: "xmark", size: 10, help: "Stop watching") { WatchSource.shared.remove(watcher.id) }
            }
        }
        .padding(12)
        .islandCard()
        .animation(IslandTheme.shift, value: watcher.mode)
        .islandTyping(watcher.mode == .text)
        .onAppear { phrase = watcher.phrase }
    }
}
