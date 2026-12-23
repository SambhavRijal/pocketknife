import AppKit
import SwiftUI
import PocketknifeKit

/// The window for one sticky note: titled (for native resizing, rounded corners and shadow)
/// but with the title bar hidden, so the SwiftUI note fills it. Non-activating, so typing in a
/// note doesn't pull Pocketknife in front of the app you're working in.
final class StickyNotePanel: NSPanel, NSWindowDelegate {
    let noteID: UUID

    init(noteID: UUID, frame: CGRect) {
        self.noteID = noteID
        super.init(
            contentRect: frame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        tabbingMode = .disallowed
        animationBehavior = .utilityWindow
        appearance = NSAppearance(named: .aqua) // pastel paper reads best with dark text
        minSize = NSSize(width: 170, height: 120)

        let hosting = NSHostingView(rootView: StickyNoteView(noteID: noteID))
        hosting.sizingOptions = [] // the window decides the size, not SwiftUI
        contentView = hosting

        setFrame(frame, display: false)
        delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Pinned notes float above other apps' windows on every Space; unpinned ones behave like
    /// ordinary windows.
    func apply(pinned: Bool) {
        isFloatingPanel = pinned
        level = pinned ? .floating : .normal
        collectionBehavior = pinned ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.managed, .fullScreenAuxiliary]
    }

    /// Pocketknife has no Edit menu, so the usual editing shortcuts are routed here.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        let action: Selector?
        switch key {
        case "x": action = #selector(NSText.cut(_:))
        case "c": action = #selector(NSText.copy(_:))
        case "v": action = #selector(NSText.paste(_:))
        case "a": action = #selector(NSText.selectAll(_:))
        case "z": action = flags.contains(.shift) ? Selector(("redo:")) : Selector(("undo:"))
        case "w":
            StickyNotes.shared.close(noteID)
            return true
        case "n":
            StickyNotes.shared.newNote(color: StickyNotes.shared.note(noteID)?.color)
            return true
        default: action = nil
        }
        if let action, NSApp.sendAction(action, to: nil, from: self) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        StickyNotes.shared.frameDidChange(noteID, frame)
    }

    func windowDidResize(_ notification: Notification) {
        StickyNotes.shared.frameDidChange(noteID, frame)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        StickyNotes.shared.close(noteID)
        return false
    }
}

/// The note itself: a coloured header (colour menu, pin, new, close; drag it to move) over
/// editable text on pastel paper.
struct StickyNoteView: View {
    let noteID: UUID

    private let store = StickyNotes.shared
    @FocusState private var isEditing: Bool
    @State private var hoveringHeader = false

    var body: some View {
        if let note = store.note(noteID) {
            VStack(spacing: 0) {
                header(note)
                TextEditor(text: Binding(
                    get: { store.note(noteID)?.text ?? "" },
                    set: { store.setText(noteID, $0) }
                ))
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .focused($isEditing)
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 4)
            }
            .background(note.color.paper)
            .environment(\.colorScheme, .light)
            .ignoresSafeArea()
            .animation(PKMotion.swap, value: note.color)
            .onAppear {
                if note.isEmpty { isEditing = true }
            }
        }
    }

    private func header(_ note: StickyNote) -> some View {
        HStack(spacing: 2) {
            Menu {
                ForEach(StickyColor.allCases) { color in
                    Button {
                        store.setColor(noteID, color)
                    } label: {
                        Label(color.title, systemImage: color == note.color ? "checkmark.circle.fill" : "circle")
                    }
                }
                Divider()
                Button(note.isPinned ? "Don't Float on Top" : "Float on Top") {
                    store.togglePinned(noteID)
                }
                Button("Copy Text") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(note.text, forType: .string)
                }
                .disabled(note.isEmpty)
                Divider()
                Button("Delete Note…", role: .destructive) {
                    store.confirmDelete(noteID)
                }
            } label: {
                Image(systemName: "paintpalette")
                    .font(.system(size: 11, weight: .semibold))
            }
            .menuStyle(.button)
            .buttonStyle(PKPressStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: 22, height: 20)
            .help("Colour and options")

            headerButton(note.isPinned ? "pin.fill" : "pin",
                         help: note.isPinned ? "Floating on top — click to stop" : "Float on top") {
                store.togglePinned(noteID)
            }

            Spacer(minLength: 0)

            headerButton("plus", help: "New note") {
                store.newNote(color: note.color)
            }
            headerButton("xmark", help: note.isEmpty ? "Close (empty notes are discarded)" : "Hide note — reopen it from the Toggles tab") {
                store.close(noteID)
            }
        }
        .foregroundStyle(Color.black.opacity(hoveringHeader ? 0.65 : 0.4))
        .padding(.horizontal, 6)
        .frame(height: 26)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                note.color.header
                WindowDragArea()
            }
        }
        .onHover { hoveringHeader = $0 }
    }

    private func headerButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(PKPressStyle())
        .help(help)
    }
}

/// Lets the note's header drag its window (the real title bar is hidden under SwiftUI content).
private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.makeKey()
            window?.performDrag(with: event)
        }
    }
}
