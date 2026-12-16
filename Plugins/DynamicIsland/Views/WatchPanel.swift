import SwiftUI

/// Everything being watched, with live previews and what each one should tell you.
struct WatchPanel: View {
    private var source: WatchSource { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if source.watchers.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "eye.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Watch any part of any window")
                            .font(.system(size: 13, weight: .semibold))
                        Text("A build log, a progress bar, a price, a chat. The island tells you when it changes.")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.55))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 8) {
                        ForEach(source.watchers) { watcher in
                            WatcherRow(watcher: watcher)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
            HStack {
                IslandChip(title: "Watch Part of a Window", symbol: "viewfinder", prominent: true) {
                    source.pickRegion()
                }
                Spacer(minLength: 0)
                if case .needsPermission(_) = source.status {
                    Text("Needs Screen Recording")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                }
            }
        }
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
            .frame(width: 96, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(watcher.isMoving ? 0.8 : 0.25), lineWidth: 1))

            VStack(alignment: .leading, spacing: 4) {
                Text(watcher.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Text("\(watcher.appName) · \(watcher.status)")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Menu {
                        ForEach(Watcher.Mode.allCases) { mode in
                            Button(mode.title) { WatchSource.shared.setMode(watcher.id, mode, phrase: phrase) }
                        }
                    } label: {
                        Text(watcher.mode.title)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    if watcher.mode == .text {
                        TextField("word", text: $phrase)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11))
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
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
        .background(watcher.mode == .text ? IslandKeyFocus() : nil)
        .onAppear { phrase = watcher.phrase }
    }
}
