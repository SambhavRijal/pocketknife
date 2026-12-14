import KeyboardShortcuts
import SwiftUI

/// Everything in the Utilities tab. Each one opens its own panel inside the popover.
enum UtilityItem: String, CaseIterable, Identifiable {
    case screenshots, screenRecording, quickPanel, clipboard, appUpdates, cleaner, homebrew,
         mediaTools, windowLayout, uninstaller, cleanURL, keyboardSounds, scratchpad

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screenshots: "Screenshot"
        case .screenRecording: "Screen recording"
        case .quickPanel: "Quick panel"
        case .clipboard: "Clipboard"
        case .appUpdates: "App updates"
        case .cleaner: "Cleaner"
        case .homebrew: "Homebrew"
        case .mediaTools: "Media tools"
        case .windowLayout: "Window layout"
        case .uninstaller: "Uninstaller"
        case .cleanURL: "Clean URL"
        case .keyboardSounds: "Keyboard sounds"
        case .scratchpad: "Scratchpad"
        }
    }

    var subtitle: String {
        switch self {
        case .screenshots: "Recent captures"
        case .screenRecording: "Screen, window or area, with audio"
        case .quickPanel: "Your favourite tools, anywhere"
        case .clipboard: "Everything you've copied"
        case .appUpdates: "Homebrew, App Store and developer updates"
        case .cleaner: "Caches, logs and leftovers"
        case .homebrew: "Install and remove packages"
        case .mediaTools: "Compress, convert, GIFs, watermarks"
        case .windowLayout: "Snap windows into place"
        case .uninstaller: "Remove apps and their leftovers"
        case .cleanURL: "Strip tracking from links"
        case .keyboardSounds: "Mechanical switch clicks, EQ & bass"
        case .scratchpad: "Quick notes in tabs"
        }
    }

    var symbol: String {
        switch self {
        case .screenshots: "camera.viewfinder"
        case .screenRecording: "record.circle.fill"
        case .quickPanel: "square.grid.2x2.fill"
        case .clipboard: "doc.on.clipboard.fill"
        case .appUpdates: "arrow.down.app.fill"
        case .cleaner: "sparkles"
        case .homebrew: "shippingbox.fill"
        case .mediaTools: "photo.on.rectangle.angled"
        case .windowLayout: "rectangle.split.2x1.fill"
        case .uninstaller: "xmark.app.fill"
        case .cleanURL: "link"
        case .keyboardSounds: "keyboard.fill"
        case .scratchpad: "note.text"
        }
    }

    var color: Color {
        switch self {
        case .screenshots: .pink
        case .screenRecording: .red
        case .quickPanel: .orange
        case .clipboard: .teal
        case .appUpdates: .blue
        case .cleaner: .purple
        case .homebrew: .orange
        case .mediaTools: .indigo
        case .windowLayout: .blue
        case .uninstaller: .red
        case .cleanURL: .green
        case .keyboardSounds: .orange
        case .scratchpad: .yellow
        }
    }

    /// The global shortcut shown as a chip on the row, if one is set.
    var shortcut: KeyboardShortcuts.Name? {
        switch self {
        case .quickPanel: .quickPanel
        case .scratchpad: .scratchpad
        case .cleanURL: .cleanURL
        case .keyboardSounds: .keyboardSounds
        default: nil
        }
    }

    /// The panel shown when the row is opened.
    @MainActor @ViewBuilder
    var panel: some View {
        switch self {
        case .screenshots: ScreenshotsPanel()
        case .screenRecording: ScreenRecordingPanel()
        case .quickPanel: QuickPanelPanel()
        case .clipboard: ClipboardPanel()
        case .appUpdates: AppUpdatesPanel()
        case .cleaner: CleanerPanel()
        case .homebrew: HomebrewPanel()
        case .mediaTools: MediaToolsPanel()
        case .windowLayout: WindowLayoutPanel()
        case .uninstaller: UninstallerPanel()
        case .cleanURL: CleanURLPanel()
        case .keyboardSounds: KeyboardSoundsPanel()
        case .scratchpad: ScratchpadPanel()
        }
    }
}

/// The Utilities tab: a list of rows, each opening its utility's panel with a back button.
struct UtilitiesView: View {
    @AppStorage("menu.openUtility") private var openRaw = ""
    @Environment(\.colorScheme) private var scheme

    private var open: UtilityItem? { UtilityItem(rawValue: openRaw) }

    var body: some View {
        if let open {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { openRaw = "" }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24)
                            .panelCard(cornerRadius: 7)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .help("Back to Utilities")

                    Label(open.title, systemImage: open.symbol)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(open.color, .primary)
                        .lineLimit(1)
                    Spacer()
                }
                open.panel
            }
            .transition(.move(edge: .trailing).combined(with: .opacity))
        } else {
            PKCard {
                VStack(spacing: 0) {
                    ForEach(Array(UtilityItem.allCases.enumerated()), id: \.element) { index, item in
                        if index > 0 { PKDivider() }
                        UtilityRow(item: item) {
                            withAnimation(.easeOut(duration: 0.15)) { openRaw = item.rawValue }
                        }
                    }
                }
            }
            .transition(.opacity)
        }
    }
}

private struct UtilityRow: View {
    let item: UtilityItem
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: item.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(item.color)
                    .frame(width: 26, height: 26)
                    .background(item.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.system(size: 12.5, weight: .medium))
                    Text(item.subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if let name = item.shortcut, let shortcut = KeyboardShortcuts.getShortcut(for: name) {
                    Text(shortcut.description)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(hovering ? 0.06 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
