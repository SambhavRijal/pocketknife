import AppKit
import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

/// Body of the Clipboard drill-in panel in the popover's Utilities tab (the lead draws the
/// back button and title). Search, pinned + recent items, click to copy, hover to pin/delete.
struct ClipboardPanel: View {
    private let history = ClipboardHistory.shared
    @State private var query = ""
    @State private var confirmingClear = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 8) {
            if !history.isEnabled {
                disabledCard
            }

            summary
            searchField

            let results = history.search(query)
            PKCard {
                if results.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            let pinned = results.filter(\.isPinned)
                            let recent = results.filter { !$0.isPinned }
                            if !pinned.isEmpty {
                                sectionTitle("Pinned", symbol: "pin.fill", color: .orange)
                                ForEach(pinned) { item in
                                    ClipboardPanelRow(item: item)
                                }
                                if !recent.isEmpty {
                                    PKDivider().padding(.vertical, 4)
                                }
                            }
                            if !recent.isEmpty {
                                sectionTitle(query.isEmpty ? "Recent" : "Matches", symbol: "clock", color: .blue)
                                ForEach(recent) { item in
                                    ClipboardPanelRow(item: item)
                                }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 330)
                }
            }

            HStack(spacing: 6) {
                Button {
                    ClipboardWindowController.shared.showFromPopover()
                } label: {
                    Label("Open Window", systemImage: "macwindow")
                }
                .buttonStyle(ChipButtonStyle(isSelected: false))
                .disabled(!history.isEnabled)
                .help(windowHelp)

                Button {
                    clearTapped()
                } label: {
                    Label(confirmingClear ? "Confirm Clear" : "Clear History", systemImage: "trash")
                }
                .buttonStyle(ChipButtonStyle(isSelected: false, isDestructive: true))
                .disabled(history.items.allSatisfy(\.isPinned))
                .help("Removes everything except pinned items. The current clipboard is kept.")
            }
        }
        .pkAccent()
        .onDisappear {
            resetTask?.cancel()
            confirmingClear = false
        }
    }

    // MARK: - Parts

    private var summary: some View {
        HStack(spacing: 6) {
            PKBadge(text: history.isEnabled ? "Recording" : "Paused", color: history.isEnabled ? .green : .secondary)
            Text("\(history.items.count) items" + (history.pinnedCount > 0 ? " · \(history.pinnedCount) pinned" : ""))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer(minLength: 4)
            if let shortcut = KeyboardShortcuts.getShortcut(for: .clipboardHistory) {
                ClipboardKeyChip(text: shortcut.description)
                    .help("Opens the clipboard window anywhere")
            }
        }
        .padding(.horizontal, 2)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Search", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(PKPressStyle())
                .help("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .panelCard(cornerRadius: 8)
    }

    private var disabledCard: some View {
        HStack(spacing: 9) {
            Image(systemName: "pause.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("History is off")
                    .font(.system(size: 12, weight: .semibold))
                Text("New copies aren't being recorded.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            Button("Turn On") { history.isEnabled = true }
                .controlSize(.small)
        }
        .padding(10)
        .panelCard()
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: query.isEmpty ? "doc.on.clipboard" : "magnifyingglass")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(.tertiary)
            Text(query.isEmpty ? "Nothing copied yet" : "No matches")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            if query.isEmpty {
                Text("Copy text, images or files and they'll show up here.")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 12)
    }

    private func sectionTitle(_ title: String, symbol: String, color: Color) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.top, 2)
        .padding(.bottom, 3)
    }

    private var windowHelp: String {
        if let shortcut = KeyboardShortcuts.getShortcut(for: .clipboardHistory) {
            return "Open the clipboard window (\(shortcut.description))"
        }
        return "Open the clipboard window"
    }

    private func clearTapped() {
        resetTask?.cancel()
        if confirmingClear {
            confirmingClear = false
            history.clearHistory(keepPinned: true)
            Toast.shared.show("Clipboard history cleared", message: history.pinnedCount > 0 ? "Pinned items were kept." : nil, symbol: "trash.fill")
        } else {
            confirmingClear = true
            resetTask = Task {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                confirmingClear = false
            }
        }
    }
}

/// One item in the popover list: click to copy, hover for pin / delete.
private struct ClipboardPanelRow: View {
    let item: ClipboardItem
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 8) {
            ClipboardItemIcon(item: item, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 11.5))
                    .lineLimit(2)
                    .truncationMode(.tail)
                ClipboardSourceLabel(item: item)
            }
            Spacer(minLength: 4)
            if hovering {
                HStack(spacing: 3) {
                    ClipboardIconButton(symbol: item.isPinned ? "pin.slash" : "pin", color: .orange,
                                        help: item.isPinned ? "Unpin" : "Pin") {
                        ClipboardHistory.shared.togglePin(item)
                    }
                    ClipboardIconButton(symbol: "trash", color: .red, help: "Delete") {
                        ClipboardHistory.shared.delete(item)
                    }
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(shape.fill(Color.primary.opacity(hovering ? 0.07 : 0)))
        .contentShape(shape)
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        .onTapGesture { copy(plainText: false) }
        .help("Click to copy")
        .contextMenu {
            Button("Copy") { copy(plainText: false) }
            if item.kind != .image {
                Button("Copy as Plain Text") { copy(plainText: true) }
            }
            Divider()
            Button(item.isPinned ? "Unpin" : "Pin") { ClipboardHistory.shared.togglePin(item) }
            Button("Delete", role: .destructive) { ClipboardHistory.shared.delete(item) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Copies to the clipboard")
    }

    private func copy(plainText: Bool) {
        if ClipboardHistory.shared.copy(item, plainText: plainText) {
            Toast.shared.show(plainText ? "Copied as plain text" : "Copied",
                              message: item.kind == .image ? item.title : String(item.title.prefix(80)),
                              symbol: "doc.on.clipboard.fill")
        } else {
            Toast.shared.show("Couldn't copy", message: item.kind == .files ? "The files no longer exist." : nil,
                              symbol: "exclamationmark.triangle.fill")
        }
    }
}
