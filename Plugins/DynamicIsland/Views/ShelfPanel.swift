import AppKit
import QuickLookThumbnailing
import SwiftUI

/// Files waiting to be dragged out somewhere else.
struct ShelfPanel: View {
    private var store: ShelfStore { .shared }
    private var options: ShelfOptions { IslandSettings.shared.config.shelf }

    private var emptyDetail: String {
        let hours = Int(options.keepHours)
        return hours > 0 ? "Drop files here. They stay for \(hours) \(hours == 1 ? "hour" : "hours")."
            : "Drop files here. They stay until Pocketknife quits."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: IslandTheme.sectionSpacing) {
            if store.isDraggingFiles {
                DropZone(hasItems: !store.items.isEmpty).transition(IslandTheme.swapTransition)
            } else if store.items.isEmpty {
                IslandEmptyState(title: "Nothing on the shelf", detail: emptyDetail, symbol: "tray.and.arrow.down.fill")
                    .transition(IslandTheme.swapTransition)
            } else {
                FittedScroll(maxHeight: 224) {
                    // Tiles share the whole row, so there is no empty strip at its end.
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 10)], spacing: 10) {
                        ForEach(store.items) { item in
                            ShelfItemView(item: item).transition(IslandTheme.itemTransition)
                        }
                    }
                }
                HStack(spacing: 8) {
                    if options.airDrop {
                        IslandChip(title: "AirDrop", symbol: "square.and.arrow.up") { store.airDrop(store.items) }
                    }
                    IslandChip(title: "Clear", symbol: "trash") { store.clear() }
                    Spacer()
                    Text("\(store.items.count) item\(store.items.count == 1 ? "" : "s")\(IslandTheme.isNarrow ? "" : " · drag out to use")")
                        .lineLimit(1)
                        .font(IslandTheme.font(.caption))
                        .foregroundStyle(IslandTheme.inkSoft)
                        .contentTransition(.numericText())
                }
            }
        }
        .animation(IslandTheme.shift, value: store.items.map(\.id))
        .animation(IslandTheme.swap, value: store.isDraggingFiles)
    }
}

/// Shown while files are dragged anywhere on screen: the island has opened to catch them.
struct DropZone: View {
    let hasItems: Bool
    @State private var pulse = false

    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(pulse ? 0.95 : 0.5),
                          style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.accentColor.opacity(pulse ? 0.16 : 0.08)))
            .frame(height: 110)
            .overlay(
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(IslandTheme.icon(20))
                        .symbolEffect(.bounce, value: pulse)
                    Text("Drop to keep it on the Shelf")
                        .font(IslandTheme.font(.label))
                    Text(hasItems ? "Adds to what's already there" : "Drag it back out whenever you need it")
                        .font(IslandTheme.font(.caption))
                        .foregroundStyle(IslandTheme.inkSoft)
                }
            )
            .onAppear {
                guard !IslandTheme.reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
            }
    }
}

struct ShelfItemView: View {
    let item: ShelfItem
    @State private var thumbnail: NSImage?
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: thumbnail ?? NSWorkspace.shared.icon(forFile: item.url.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 48, height: 48)
            Text(item.url.lastPathComponent)
                .font(IslandTheme.font(.caption))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
        }
        .padding(8)
        .islandCard(hovering ? IslandTheme.surfaceHover : IslandTheme.surface, radius: IslandTheme.innerRadius)
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button { ShelfStore.shared.remove(item) } label: {
                    Image(systemName: "xmark.circle.fill").font(IslandTheme.icon(13))
                        .foregroundStyle(IslandTheme.inkSoft)
                }
                .buttonStyle(IslandPressStyle())
                .help("Remove from the shelf")
                .accessibilityLabel("Remove \(item.url.lastPathComponent) from the shelf")
                .offset(x: 3, y: -3)
                .transition(IslandTheme.itemTransition)
            }
        }
        .onHover { hovering = $0 }
        .animation(IslandTheme.hover, value: hovering)
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(item.url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Button("AirDrop") { ShelfStore.shared.airDrop([item]) }
            Divider()
            Button("Remove from Shelf") { ShelfStore.shared.remove(item) }
        }
        .task(id: item.url) {
            let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 48, height: 48),
                                                       scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                       representationTypes: .thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                thumbnail = rep.nsImage
            }
        }
    }
}
