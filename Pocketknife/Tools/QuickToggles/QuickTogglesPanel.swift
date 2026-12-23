import SwiftUI
import PocketknifeKit

/// The Toggles tab: a grid of system switches (scroll direction, Dock, Finder, appearance)
/// and one-shot actions, then the sticky notes card. Each switch shows the system's real
/// state, re-read whenever the tab appears.
struct QuickTogglesPanel: View {
    private let toggles = QuickToggles.shared
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    var body: some View {
        VStack(spacing: 8) {
            PKGlassGroup(spacing: 8) {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(QuickToggle.allCases) { toggle in
                        if toggle == .scrollReverser {
                            ScrollReverserTile()
                        } else {
                            QuickToggleTile(
                                toggle: toggle,
                                isOn: !toggle.isAction && toggles.isOn(toggle),
                                isBusy: toggles.busy.contains(toggle)
                            ) {
                                toggles.perform(toggle)
                            }
                        }
                    }
                }
            }
            StickyNotesCard()
        }
        .onAppear { toggles.refresh() }
    }
}

/// Scroll Reverser's tile: lit while it's on; a click opens its panel (devices and options),
/// like the Scroll Reverser app's window. Right-click turns it on or off.
private struct ScrollReverserTile: View {
    private let reverser = ScrollReverser.shared
    @State private var showsPanel = false

    var body: some View {
        QuickToggleTile(toggle: .scrollReverser, isOn: reverser.isEnabled, isBusy: false) {
            showsPanel.toggle()
        }
        .popover(isPresented: $showsPanel, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Scroll Reverser")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .padding(.horizontal, 2)
                ScrollReverserPanel()
            }
            .frame(width: 308)
            .padding(12)
            .pkAccent()
        }
        .contextMenu {
            Button(reverser.isEnabled ? "Turn Off Scroll Reverser" : "Turn On Scroll Reverser") {
                reverser.isEnabled.toggle()
            }
        }
    }
}

/// A coloured circle icon, title and state. The circle fills with the toggle's colour while on.
private struct QuickToggleTile: View {
    let toggle: QuickToggle
    let isOn: Bool
    let isBusy: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(isOn ? AnyShapeStyle(toggle.tint.gradient) : AnyShapeStyle(toggle.tint.opacity(0.16)))
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: isOn ? toggle.activeSymbol : toggle.symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(isOn ? Color.white : toggle.tint)
                    }
                }
                .frame(width: 34, height: 34)
                .shadow(color: isOn ? toggle.tint.opacity(0.45) : .clear, radius: 5, y: 1)

                Text(toggle.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Text(toggle.subtitle(isOn: isOn))
                    .font(.system(size: 9.5))
                    .foregroundStyle(isOn ? toggle.tint : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 86)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
            .pkSurface(cornerRadius: 16, highlighted: hovering)
            .animation(PKMotion.swap, value: isOn)
        }
        .buttonStyle(PKPressStyle())
        .disabled(isBusy)
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        .help(toggle.help)
        .accessibilityLabel(toggle.title)
        .accessibilityValue(toggle.isAction ? "" : (isOn ? "On" : "Off"))
    }
}

// MARK: - Sticky notes

/// "New note" in any colour, then the saved notes: click one to bring it up, the eye to
/// show or hide it, the bin to delete it.
private struct StickyNotesCard: View {
    private let store = StickyNotes.shared
    private static let maxRows = 6

    var body: some View {
        let notes = Array(store.notes.reversed()) // newest first

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(Color.yellow.gradient)
                    Image(systemName: "note.text")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 22, height: 22)

                Text("Sticky Notes")
                    .font(.system(size: 13, weight: .semibold))

                Spacer(minLength: 4)

                if !notes.isEmpty {
                    Button(store.visibleCount > 0 ? "Hide All" : "Show All") {
                        if store.visibleCount > 0 {
                            store.hideAll()
                        } else {
                            store.showAll()
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                }
            }

            HStack(spacing: 6) {
                Button {
                    newNote(nil)
                } label: {
                    Label("New Note", systemImage: "plus")
                }
                .buttonStyle(ChipButtonStyle(isSelected: true))
                .frame(maxWidth: 110)

                Spacer(minLength: 2)

                ForEach(StickyColor.allCases) { color in
                    Button {
                        newNote(color)
                    } label: {
                        Circle()
                            .fill(color.header.gradient)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.7))
                            .frame(width: 16, height: 16)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PKPressStyle())
                    .help("New \(color.title.lowercased()) note")
                }
            }

            if !notes.isEmpty {
                VStack(spacing: 2) {
                    ForEach(notes.prefix(Self.maxRows)) { note in
                        StickyNoteRow(note: note)
                    }
                }
                if notes.count > Self.maxRows {
                    Text("+\(notes.count - Self.maxRows) more")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 6)
                }
            }
        }
        .padding(12)
        .pkSurface(panel: true)
    }

    private func newNote(_ color: StickyColor?) {
        MenuBarPopover.dismiss()
        store.newNote(color: color)
    }
}

private struct StickyNoteRow: View {
    let note: StickyNote
    private let store = StickyNotes.shared
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Button {
                MenuBarPopover.dismiss()
                store.show(note.id)
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(note.color.header)
                        .frame(width: 8, height: 8)
                    Text(note.title)
                        .font(.system(size: 12))
                        .foregroundStyle(note.isEmpty || !note.isVisible ? Color.secondary : Color.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if note.isPinned && note.isVisible {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PKPressStyle())
            .help("Show this note")

            Button {
                store.toggleVisibility(note.id)
            } label: {
                Image(systemName: note.isVisible ? "eye" : "eye.slash")
                    .frame(width: 20, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PKPressStyle())
            .foregroundStyle(note.isVisible ? Color.accentColor : Color.secondary)
            .help(note.isVisible ? "Hide" : "Show")

            Button {
                store.confirmDelete(note.id)
            } label: {
                Image(systemName: "trash")
                    .frame(width: 20, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PKPressStyle())
            .foregroundStyle(hovering ? Color.red : Color.secondary)
            .help("Delete")
        }
        .font(.system(size: 11))
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.07 : 0))
        )
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
    }
}
