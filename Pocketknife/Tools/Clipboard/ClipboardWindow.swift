import AppKit
import SwiftUI
import PocketknifeKit

// The floating clipboard history (default ⌃⌥⌘V): a non-activating panel near the pointer, so the
// app you were typing in stays frontmost and receives the paste.
//
// Keys: ↑/↓ select · ↩ paste · ⌥↩ paste as plain text · ⌘1–9 quick paste (⌥ for plain)
//       ⌘P pin · ⌘⌫ delete · esc clear search / close

/// Selection and search for the history window.
@Observable @MainActor
final class ClipboardWindowModel {
    var query = "" {
        didSet {
            if query != oldValue { selection = 0 }
        }
    }
    var selection = 0
    /// Bumped to move keyboard focus to the search field.
    var focusRequest = 0

    var results: [ClipboardItem] { ClipboardHistory.shared.search(query) }

    var selectedItem: ClipboardItem? {
        let results = results
        return results.indices.contains(selection) ? results[selection] : nil
    }

    func move(_ delta: Int) {
        let count = results.count
        guard count > 0 else { return }
        selection = min(max(selection + delta, 0), count - 1)
    }

    func clampSelection() {
        selection = min(selection, max(results.count - 1, 0))
    }

    func reset() {
        query = ""
        selection = 0
    }
}

/// Borderless, non-activating, can still take keyboard focus for the search field.
final class ClipboardHistoryPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        isMovableByWindowBackground = true
        tabbingMode = .disallowed
        animationBehavior = .utilityWindow
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class ClipboardWindowController: NSObject, NSWindowDelegate {
    static let shared = ClipboardWindowController()
    static let size = NSSize(width: 400, height: 500)

    let model = ClipboardWindowModel()

    private var panel: ClipboardHistoryPanel?
    private var keyMonitor: Any?
    /// The app that was frontmost when the window opened; pastes go there.
    private var target: NSRunningApplication?

    private override init() {
        super.init()
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() {
        if isVisible { close() } else { show() }
    }

    func show() {
        let history = ClipboardHistory.shared
        guard history.isEnabled else {
            Toast.shared.show("Clipboard history is off", message: "Turn it on in Settings ▸ Clipboard.", symbol: "doc.on.clipboard")
            return
        }
        target = history.pasteTarget
        model.reset()

        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrameOrigin(origin(for: panel.frame.size))
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        installKeyMonitor()
        Task { @MainActor in
            self.model.focusRequest += 1
        }
    }

    /// Opens the window from the popover (closes the popover first).
    func showFromPopover() {
        MenuBarPopover.dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            self.show()
        }
    }

    func close() {
        removeKeyMonitor()
        panel?.orderOut(nil)
    }

    func paste(_ item: ClipboardItem, plainText: Bool) {
        let target = self.target
        close()
        ClipboardPaster.paste(item, plainText: plainText, into: target)
    }

    func delete(_ item: ClipboardItem) {
        ClipboardHistory.shared.delete(item)
        model.clampSelection()
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        // Clicking anywhere else dismisses it, like Spotlight.
        close()
    }

    // MARK: - Private

    private func makePanel() -> ClipboardHistoryPanel {
        let size = Self.size
        let panel = ClipboardHistoryPanel(contentRect: NSRect(origin: .zero, size: size))
        let hosting = NSHostingView(rootView: ClipboardWindowView(model: model))
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hosting
        panel.delegate = self
        return panel
    }

    private func origin(for size: NSSize) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return .zero }
        var origin = NSPoint(x: mouse.x - 30, y: mouse.y - size.height + 20)
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        return origin
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated {
                ClipboardWindowController.shared.handle(event)
            }
            return handled ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }

    /// Returns true when the key was used here (and shouldn't reach the search field).
    private func handle(_ event: NSEvent) -> Bool {
        guard let panel, event.window === panel else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command)
        let option = flags.contains(.option)

        switch event.keyCode {
        case 125: // ↓
            model.move(1)
            return true
        case 126: // ↑
            model.move(-1)
            return true
        case 121: // page down
            model.move(8)
            return true
        case 116: // page up
            model.move(-8)
            return true
        case 36, 76: // return, enter
            if let item = model.selectedItem {
                paste(item, plainText: option)
            }
            return true
        case 53: // escape
            if model.query.isEmpty {
                close()
            } else {
                model.query = ""
            }
            return true
        case 51, 117: // delete, forward delete
            guard command, let item = model.selectedItem else { return false }
            delete(item)
            return true
        default:
            break
        }

        guard command, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }

        if let digit = Int(key), (1...9).contains(digit) {
            let results = model.results
            if results.indices.contains(digit - 1) {
                paste(results[digit - 1], plainText: option)
            }
            return true
        }

        // Pocketknife has no Edit menu, so route the text-editing shortcuts to the search field.
        let responder = panel.firstResponder
        switch key {
        case "p":
            if let item = model.selectedItem {
                ClipboardHistory.shared.togglePin(item)
            }
            return true
        case "w":
            close()
            return true
        case "a":
            return responder?.tryToPerform(#selector(NSText.selectAll(_:)), with: nil) ?? false
        case "c":
            return responder?.tryToPerform(#selector(NSText.copy(_:)), with: nil) ?? false
        case "x":
            return responder?.tryToPerform(#selector(NSText.cut(_:)), with: nil) ?? false
        case "v":
            return responder?.tryToPerform(#selector(NSText.paste(_:)), with: nil) ?? false
        default:
            return false
        }
    }
}

// MARK: - View

struct ClipboardWindowView: View {
    @Bindable var model: ClipboardWindowModel
    @FocusState private var searchFocused: Bool
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let results = model.results
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        VStack(spacing: 0) {
            searchBar(count: results.count)
            hairline

            if results.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list(results)
            }

            if results.indices.contains(model.selection) {
                hairline
                ClipboardPreview(item: results[model.selection])
            }

            hairline
            footer
        }
        .frame(width: ClipboardWindowController.size.width, height: ClipboardWindowController.size.height)
        .background(ClipboardVisualEffect())
        .clipShape(shape)
        .overlay(shape.strokeBorder(PanelChrome.border(scheme), lineWidth: 0.8))
        .pkAccent()
        .onAppear { searchFocused = true }
        .onChange(of: model.focusRequest) {
            searchFocused = true
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(PanelChrome.border(scheme))
            .frame(height: max(0.7, 1 / displayScale))
    }

    private func searchBar(count: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Search clipboard", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($searchFocused)
            Text("\(count)")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
    }

    private func list(_ results: [ClipboardItem]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                        ClipboardWindowRow(item: item, index: index, isSelected: index == model.selection)
                            .id(item.id)
                    }
                }
                .padding(6)
            }
            .onChange(of: model.selection) {
                let current = model.results
                guard current.indices.contains(model.selection) else { return }
                proxy.scrollTo(current[model.selection].id)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: model.query.isEmpty ? "doc.on.clipboard" : "magnifyingglass")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
            Text(model.query.isEmpty ? "Nothing copied yet" : "No matches")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            hint("↩", "Paste")
            hint("⌥↩", "Plain text")
            hint("⌘P", "Pin")
            hint("⌘⌫", "Delete")
            Spacer(minLength: 4)
            if !ClipboardPaster.canPaste {
                Label("Copy only", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.orange)
                    .help("Allow Accessibility for Pocketknife (System Settings ▸ Privacy & Security) to paste automatically.")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
    }

    private func hint(_ key: String, _ title: String) -> some View {
        HStack(spacing: 4) {
            ClipboardKeyChip(text: key)
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }
}

private struct ClipboardWindowRow: View {
    let item: ClipboardItem
    let index: Int
    let isSelected: Bool
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 10) {
            ClipboardItemIcon(item: item, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 12.5))
                    .lineLimit(2)
                    .truncationMode(.tail)
                ClipboardSourceLabel(item: item)
            }
            Spacer(minLength: 6)
            if hovering {
                ClipboardIconButton(symbol: item.isPinned ? "pin.slash" : "pin", color: .orange,
                                    help: item.isPinned ? "Unpin" : "Pin") {
                    ClipboardHistory.shared.togglePin(item)
                }
                ClipboardIconButton(symbol: "trash", color: .red, help: "Delete") {
                    ClipboardWindowController.shared.delete(item)
                }
            } else {
                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.orange)
                }
                if index < 9 {
                    ClipboardKeyChip(text: "⌘\(index + 1)")
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(shape.fill(isSelected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(hovering ? 0.06 : 0)))
        .contentShape(shape)
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        .onTapGesture {
            ClipboardWindowController.shared.paste(item, plainText: false)
        }
        .contextMenu {
            Button("Paste") { ClipboardWindowController.shared.paste(item, plainText: false) }
            if item.kind != .image {
                Button("Paste as Plain Text") { ClipboardWindowController.shared.paste(item, plainText: true) }
            }
            Divider()
            Button(item.isPinned ? "Unpin" : "Pin") { ClipboardHistory.shared.togglePin(item) }
            Button("Delete", role: .destructive) { ClipboardWindowController.shared.delete(item) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}

/// Larger look at the selected item, under the list.
private struct ClipboardPreview: View {
    let item: ClipboardItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                switch item.kind {
                case .image:
                    if let image = ClipboardHistory.shared.thumbnail(for: item) {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                case .text:
                    Text(String((item.text ?? "").prefix(1_500)))
                        .font(.system(size: 11.5))
                        .lineLimit(5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                case .files:
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach((item.filePaths ?? []).prefix(4), id: \.self) { path in
                            HStack(spacing: 6) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                                    .resizable()
                                    .frame(width: 14, height: 14)
                                Text((path as NSString).abbreviatingWithTildeInPath)
                                    .font(.system(size: 11))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        if (item.filePaths?.count ?? 0) > 4 {
                            Text("and \((item.filePaths?.count ?? 0) - 4) more")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            HStack {
                ClipboardSourceLabel(item: item)
                Spacer(minLength: 6)
                Text(item.detail)
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(height: 120)
    }
}
