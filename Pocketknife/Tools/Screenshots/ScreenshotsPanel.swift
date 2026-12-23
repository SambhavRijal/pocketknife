import AppKit
import SwiftUI
import PocketknifeKit

/// The Screenshots tab: the newest capture large on top, then a grid of recent ones.
/// Click to Quick Look, hover for actions, drag a thumbnail out into any app.
struct ScreenshotsPanel: View {
    private let library = ScreenshotLibrary.shared

    private var spinner: some View {
        HStack {
            Spacer()
            ProgressView().controlSize(.small)
            Spacer()
        }
        .padding(.vertical, 24)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScreenshotsHeader()
            content
        }
        .onAppear { library.startWatching() }
        .onDisappear { library.stopWatching() }
    }

    @ViewBuilder
    private var content: some View {
        switch library.status {
        case .denied:
            ScreenshotsAccessCard(folder: library.folder)
        case .failed(let message):
            ScreenshotsMessageCard(symbol: "exclamationmark.triangle.fill", color: .orange,
                                   title: "Couldn't read the folder", message: message)
        case .idle:
            spinner
        case .loading where library.items.isEmpty:
            spinner
        default:
            if let newest = library.items.first {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    ScreenshotsGallery(newest: newest, others: Array(library.items.dropFirst()), now: context.date)
                }
            } else {
                ScreenshotsMessageCard(symbol: "camera.viewfinder", color: .pink,
                                       title: "No screenshots yet",
                                       message: "Press ⇧⌘3, ⇧⌘4 or ⇧⌘5, or use Take Screenshot above.")
            }
        }
    }
}

// MARK: - Header

/// Title, where screenshots are saved, and the Take / Open Folder buttons.
private struct ScreenshotsHeader: View {
    private let library = ScreenshotLibrary.shared

    var body: some View {
        PKCard {
            PKCardSection {
                HStack(spacing: 10) {
                    Image(systemName: "camera.viewfinder")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(
                            LinearGradient(colors: [.pink, .orange], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Screenshots")
                            .font(.system(size: 13, weight: .semibold))
                        Text(displayPath(library.folder))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 6)
                    if !library.items.isEmpty {
                        Text("\(library.items.count)")
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .help("Recent captures shown")
                    }
                }

                HStack(spacing: 6) {
                    Button {
                        library.takeScreenshot()
                    } label: {
                        Label("Take Screenshot", systemImage: "plus.viewfinder")
                    }
                    .buttonStyle(ChipButtonStyle(isSelected: true))
                    .help("Drag to capture an area, press Space for a window, Esc to cancel")

                    Button {
                        library.openFolder()
                    } label: {
                        Label("Open Folder", systemImage: "folder")
                    }
                    .buttonStyle(ChipButtonStyle(isSelected: false))
                    .help(library.folder.path)
                }
            }
        }
    }

    private func displayPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path
        return path.hasPrefix(home) ? "~" + String(path.dropFirst(home.count)) : path
    }
}

// MARK: - Gallery

private struct ScreenshotsGallery: View {
    let newest: ScreenshotItem
    let others: [ScreenshotItem]
    let now: Date

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top), count: 3)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScreenshotTile(item: newest, now: now, large: true)

            if !others.isEmpty {
                Text("Earlier")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 2)

                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(others) { item in
                        ScreenshotTile(item: item, now: now, large: false)
                    }
                }
            }
        }
        .padding(10)
        .panelCard()
    }
}

/// One capture: thumbnail, relative time, hover actions, drag-out and a context menu.
private struct ScreenshotTile: View {
    let item: ScreenshotItem
    let now: Date
    let large: Bool

    private let library = ScreenshotLibrary.shared
    @State private var image: NSImage?
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    private var thumbnailHeight: CGFloat { large ? 150 : 58 }
    private var cornerRadius: CGFloat { large ? 9 : 7 }
    private var requestSize: CGSize { large ? CGSize(width: 300, height: 190) : CGSize(width: 120, height: 80) }

    var body: some View {
        VStack(alignment: large ? .leading : .center, spacing: 4) {
            thumbnail
            caption
        }
        .task(id: item.url) {
            image = await ScreenshotThumbnails.shared.thumbnail(for: item.url, size: requestSize)
        }
    }

    private var thumbnail: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return Color.primary.opacity(scheme == .dark ? 0.06 : 0.05)
            .frame(maxWidth: .infinity)
            .frame(height: thumbnailHeight)
            .overlay {
                if let image {
                    if large {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .padding(4)
                    } else {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                } else {
                    Image(systemName: item.isMovie ? "film" : "photo")
                        .font(.system(size: large ? 22 : 14))
                        .foregroundStyle(.tertiary)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(hovering ? Color.accentColor.opacity(0.8) : PanelChrome.border(scheme),
                                        lineWidth: hovering ? 1.2 : 0.7))
            .overlay(alignment: .topLeading) {
                if item.isMovie {
                    Image(systemName: "video.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(Color.purple.opacity(0.9), in: Capsule())
                        .padding(5)
                }
            }
            .overlay(alignment: .bottom) {
                if hovering {
                    actions
                        .padding(large ? 8 : 4)
                        .transition(.opacity)
                }
            }
            .contentShape(shape)
            .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
            .animation(PKMotion.hover, value: hovering)
            .onTapGesture { library.quickLook(item) }
            .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
            .contextMenu { menu }
            .help("\(item.name)\nClick to preview · drag into any app")
    }

    private var actions: some View {
        let size: CGFloat = large ? 24 : 18
        return HStack(spacing: large ? 6 : 2) {
            TileActionButton(symbol: "doc.on.doc", color: .blue, help: "Copy", size: size) { library.copy(item) }
            if !item.isMovie {
                TileActionButton(symbol: "pin.fill", color: .orange, help: "Pin to Screen", size: size) { library.pin(item) }
            }
            TileActionButton(symbol: "folder", color: .teal, help: "Reveal in Finder", size: size) { library.reveal(item) }
            if large {
                TileActionButton(symbol: "arrow.up.forward.app", color: .purple, help: "Open", size: size) { library.open(item) }
            }
            TileActionButton(symbol: "trash", color: .red, help: "Move to Trash", size: size) { library.moveToTrash(item) }
        }
        .padding(2)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var caption: some View {
        if large {
            HStack(spacing: 6) {
                Text(item.name)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(Self.relative(item.date, now: now))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        } else {
            Text(Self.relative(item.date, now: now))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var menu: some View {
        Button("Quick Look") { library.quickLook(item) }
        Button("Open") { library.open(item) }
        Divider()
        Button(item.isMovie ? "Copy Recording" : "Copy Image") { library.copy(item) }
        if !item.isMovie {
            Button("Pin to Screen") { library.pin(item) }
        }
        Button("Reveal in Finder") { library.reveal(item) }
        Divider()
        Button("Move to Trash", role: .destructive) { library.moveToTrash(item) }
    }

    /// "Just now", "5 min. ago", "yesterday"…
    private static func relative(_ date: Date, now: Date) -> String {
        if now.timeIntervalSince(date) < 45 { return "Just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

/// A small round icon button shown over a thumbnail while hovering.
private struct TileActionButton: View {
    let symbol: String
    let color: Color
    let help: String
    let size: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(hovering ? Color.white : color)
                .frame(width: size, height: size)
                .background(Circle().fill(hovering ? color : Color.black.opacity(0.35)))
                .contentShape(Circle())
        }
        .buttonStyle(PKPressStyle())
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Messages

/// Shown when macOS privacy settings block the screenshot folder.
private struct ScreenshotsAccessCard: View {
    let folder: URL
    private let library = ScreenshotLibrary.shared

    var body: some View {
        PKCard {
            PKCardSection {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Allow access to your screenshots")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("macOS is blocking Pocketknife from reading “\(folder.lastPathComponent)”. Turn it on under Privacy & Security ▸ Files and Folders, then try again.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 6) {
                    Button("Open Privacy Settings") { library.openPrivacySettings() }
                        .buttonStyle(ChipButtonStyle(isSelected: true))
                    Button("Try Again") { library.refresh() }
                        .buttonStyle(ChipButtonStyle(isSelected: false))
                }
            }
        }
    }
}

private struct ScreenshotsMessageCard: View {
    let symbol: String
    let color: Color
    let title: String
    let message: String

    var body: some View {
        PKCard {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 24))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .padding(.horizontal, 12)
        }
    }
}
