import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

// MARK: - Popover body

/// Drill-in body for Scratchpad in the popover's Utilities tab: tab chips, an editor
/// (or Markdown preview) and a button to open the full window.
struct ScratchpadPanel: View {
    private let pad = Scratchpad.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScratchpadTabStrip(compact: true)

            ScratchpadEditor(fontSize: 12)
                .frame(height: 220)
                .panelCard(cornerRadius: 10)

            HStack(spacing: 6) {
                Button {
                    pad.showsPreview.toggle()
                } label: {
                    Label(pad.showsPreview ? "Edit" : "Preview", systemImage: pad.showsPreview ? "pencil" : "eye")
                }
                .buttonStyle(ChipButtonStyle(isSelected: pad.showsPreview))
                .help("Show the note as formatted Markdown")

                Button {
                    MenuBarPopover.dismiss()
                    pad.exportSelected()
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(ChipButtonStyle(isSelected: false))
                .help("Save this tab as a Markdown file")

                Button {
                    pad.showWindow()
                } label: {
                    Label("Window", systemImage: "macwindow")
                }
                .buttonStyle(ChipButtonStyle(isSelected: false))
                .help("Open the Scratchpad in its own window")
            }

            Text("Saved automatically · \(pad.notes.count == 1 ? "1 tab" : "\(pad.notes.count) tabs")")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 4)
        }
    }
}

// MARK: - Window content

struct ScratchpadWindowView: View {
    private let pad = Scratchpad.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ScratchpadTabStrip(compact: false)
                Spacer(minLength: 0)
                toolbarButton(pad.showsPreview ? "pencil" : "eye",
                              help: pad.showsPreview ? "Edit (⌘E)" : "Markdown preview (⌘E)",
                              isOn: pad.showsPreview) {
                    pad.showsPreview.toggle()
                }
                toolbarButton(pad.alwaysOnTop ? "pin.fill" : "pin",
                              help: pad.alwaysOnTop ? "Stop keeping on top" : "Keep on top of other windows",
                              isOn: pad.alwaysOnTop) {
                    pad.alwaysOnTop.toggle()
                }
                toolbarButton("square.and.arrow.up", help: "Export as Markdown (⌘S)", isOn: false) {
                    pad.exportSelected()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 38)

            Divider()

            ScratchpadEditor(fontSize: 13)
        }
        .frame(minWidth: 300, minHeight: 200)
        .background(.regularMaterial)
    }

    private func toolbarButton(_ symbol: String, help: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 24)
                .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isOn ? Color.accentColor.opacity(0.16) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PKPressStyle())
        .help(help)
    }
}

// MARK: - Editor

/// The selected tab's text, or its Markdown preview.
struct ScratchpadEditor: View {
    var fontSize: CGFloat
    private let pad = Scratchpad.shared

    var body: some View {
        let id = pad.selectedID
        Group {
            if pad.showsPreview {
                ScrollView {
                    ScratchpadMarkdownView(text: pad.selectedNote.text, fontSize: fontSize)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
            } else {
                TextEditor(text: Binding(
                    get: { pad.note(id)?.text ?? "" },
                    set: { pad.setText($0, for: id) }
                ))
                .font(.system(size: fontSize))
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 5)
                .padding(.vertical, 6)
                .overlay(alignment: .topLeading) {
                    if pad.selectedNote.text.isEmpty {
                        Text("Type anything — it's saved as you go. Markdown works.")
                            .font(.system(size: fontSize))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                }
                .id(id) // fresh undo stack and scroll position per tab
            }
        }
    }
}

// MARK: - Tabs

/// Tab chips: click to select, double-click or right-click to rename, drag to reorder, × to close.
struct ScratchpadTabStrip: View {
    var compact: Bool
    private let pad = Scratchpad.shared

    @State private var renamingID: UUID?
    @State private var draftTitle = ""
    @State private var hoveredID: UUID?
    @FocusState private var renameFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(pad.notes) { note in
                            chip(note)
                                .id(note.id)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .scrollIndicators(.never)
                .onChange(of: pad.selectedID) { _, id in
                    withAnimation(PKMotion.shift) { proxy.scrollTo(id) }
                }
            }

            Button {
                pad.addTab()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.08), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(PKPressStyle())
            .help("New tab (⌘T)")
        }
    }

    @ViewBuilder
    private func chip(_ note: ScratchNote) -> some View {
        let isSelected = note.id == pad.selectedID
        if renamingID == note.id {
            TextField("Tab name", text: $draftTitle)
                .textFieldStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 110)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.15), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.6)))
                .focused($renameFocused)
                .onSubmit(commitRename)
                .onExitCommand { renamingID = nil }
                .onChange(of: renameFocused) { _, focused in
                    if !focused { commitRename() }
                }
        } else {
            HStack(spacing: 4) {
                Text(note.displayTitle)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                if isSelected || hoveredID == note.id {
                    Button {
                        pad.closeTab(note.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 7.5, weight: .bold))
                            .frame(width: 13, height: 13)
                            .background(Color.primary.opacity(0.10), in: Circle())
                    }
                    .buttonStyle(PKPressStyle())
                    .help("Close tab")
                }
            }
            .padding(.leading, 9)
            .padding(.trailing, isSelected || hoveredID == note.id ? 4 : 9)
            .padding(.vertical, 4)
            .frame(maxWidth: compact ? 130 : 170)
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .background(isSelected ? Appearance.shared.accentColor : Color.primary.opacity(0.08), in: Capsule())
            .contentShape(Capsule())
            .onTapGesture(count: 2) { startRename(note) }
            .onTapGesture { pad.selectedID = note.id }
            .onHover { inside in
                if inside {
                    hoveredID = note.id
                } else if hoveredID == note.id {
                    hoveredID = nil
                }
            }
            .draggable(note.id.uuidString)
            .dropDestination(for: String.self) { items, _ in
                guard let raw = items.first, let dragged = UUID(uuidString: raw) else { return false }
                withAnimation(PKMotion.shift) { pad.move(dragged, before: note.id) }
                return true
            }
            .contextMenu {
                Button("Rename…") { startRename(note) }
                Button("Move Left") { pad.move(note.id, by: -1) }
                    .disabled(!pad.canMove(note.id, by: -1))
                Button("Move Right") { pad.move(note.id, by: 1) }
                    .disabled(!pad.canMove(note.id, by: 1))
                Divider()
                Button("Close Tab") { pad.closeTab(note.id) }
            }
            .help(note.displayTitle)
        }
    }

    private func startRename(_ note: ScratchNote) {
        pad.selectedID = note.id
        draftTitle = note.title.isEmpty ? note.displayTitle : note.title
        if draftTitle == "Untitled" { draftTitle = "" }
        renamingID = note.id
        Task { @MainActor in renameFocused = true }
    }

    private func commitRename() {
        guard let id = renamingID else { return }
        renamingID = nil
        pad.rename(id, to: draftTitle)
    }
}

// MARK: - Markdown preview

/// A light Markdown renderer: headings, lists, task boxes, quotes, code blocks and rules,
/// with inline styles (bold, italic, code, links) from `AttributedString(markdown:)`.
struct ScratchpadMarkdownView: View {
    let text: String
    var fontSize: CGFloat = 13

    private enum Block {
        case heading(Int, String)
        case bullet(String, indent: Int)
        case numbered(String, String, indent: Int)
        case task(Bool, String, indent: Int)
        case quote(String)
        case code(String)
        case rule
        case paragraph(String)
        case blank
    }

    var body: some View {
        let blocks = Self.parse(text)
        VStack(alignment: .leading, spacing: 4) {
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Nothing to preview yet.")
                    .font(.system(size: fontSize))
                    .foregroundStyle(.tertiary)
            }
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func view(for block: Block) -> some View {
        switch block {
        case .heading(let level, let content):
            Text(Self.inline(content))
                .font(.system(size: fontSize + CGFloat(max(0, 4 - level) * 3), weight: level <= 2 ? .bold : .semibold))
                .padding(.top, level <= 2 ? 4 : 2)
        case .bullet(let content, let indent):
            listRow(marker: Text("•"), content: content, indent: indent)
        case .numbered(let number, let content, let indent):
            listRow(marker: Text(number + ".").monospacedDigit(), content: content, indent: indent)
        case .task(let done, let content, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: done ? "checkmark.square.fill" : "square")
                    .foregroundStyle(done ? Color.accentColor : Color.secondary)
                Text(Self.inline(content))
                    .strikethrough(done, color: .secondary)
                    .foregroundStyle(done ? Color.secondary : Color.primary)
            }
            .font(.system(size: fontSize))
            .padding(.leading, CGFloat(indent) * 14)
        case .quote(let content):
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5).fill(Color.secondary.opacity(0.5)).frame(width: 3)
                Text(Self.inline(content))
                    .font(.system(size: fontSize))
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(let content):
            Text(content)
                .font(.system(size: fontSize - 1, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .rule:
            Divider().padding(.vertical, 4)
        case .paragraph(let content):
            Text(Self.inline(content))
                .font(.system(size: fontSize))
                .fixedSize(horizontal: false, vertical: true)
        case .blank:
            Spacer().frame(height: 4)
        }
    }

    private func listRow(marker: Text, content: String, indent: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            marker.foregroundStyle(.secondary)
            Text(Self.inline(content))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: fontSize))
        .padding(.leading, CGFloat(indent) * 14)
    }

    private static func inline(_ string: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: string, options: options)) ?? AttributedString(string)
    }

    private static func parse(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var codeLines: [String]?
        var lastWasBlank = false

        for rawLine in text.components(separatedBy: .newlines) {
            if var code = codeLines {
                if rawLine.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    blocks.append(.code(code.joined(separator: "\n")))
                    codeLines = nil
                } else {
                    code.append(rawLine)
                    codeLines = code
                }
                continue
            }

            let leadingSpaces = rawLine.prefix { $0 == " " || $0 == "\t" }
            let indent = leadingSpaces.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            if line.isEmpty {
                if !lastWasBlank { blocks.append(.blank) }
                lastWasBlank = true
                continue
            }
            lastWasBlank = false

            if line.hasPrefix("```") {
                codeLines = []
            } else if let heading = headingLevel(line) {
                blocks.append(.heading(heading, String(line.dropFirst(heading)).trimmingCharacters(in: .whitespaces)))
            } else if line == "---" || line == "***" || line == "___" {
                blocks.append(.rule)
            } else if let rest = stripPrefix(line, ["- [ ] ", "* [ ] "]) {
                blocks.append(.task(false, rest, indent: indent))
            } else if let rest = stripPrefix(line, ["- [x] ", "- [X] ", "* [x] ", "* [X] "]) {
                blocks.append(.task(true, rest, indent: indent))
            } else if let rest = stripPrefix(line, ["- ", "* ", "+ "]) {
                blocks.append(.bullet(rest, indent: indent))
            } else if let match = numbered(line) {
                blocks.append(.numbered(match.0, match.1, indent: indent))
            } else if let rest = stripPrefix(line, ["> ", ">"]) {
                blocks.append(.quote(rest))
            } else {
                blocks.append(.paragraph(line))
            }
        }
        if let code = codeLines { // unclosed fence
            blocks.append(.code(code.joined(separator: "\n")))
        }
        return blocks
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    private static func stripPrefix(_ line: String, _ prefixes: [String]) -> String? {
        for prefix in prefixes where line.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count))
        }
        return nil
    }

    private static func numbered(_ line: String) -> (String, String)? {
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return (String(digits), String(rest.dropFirst(2)))
    }
}

// MARK: - Settings

/// A Form pane for Settings: the Scratchpad window shortcut and options.
struct ScratchpadSettingsView: View {
    private let pad = Scratchpad.shared

    var body: some View {
        Form {
            Section {
                LabeledContent("Show Scratchpad window") {
                    KeyboardShortcuts.Recorder(for: .scratchpad)
                }
                Toggle("Keep the window on top of other apps", isOn: Binding(
                    get: { pad.alwaysOnTop },
                    set: { pad.alwaysOnTop = $0 }
                ))
            } footer: {
                Text("Notes are saved automatically to ~/Library/Application Support/Pocketknife/Scratchpad.json. In the window: ⌘T new tab, ⌘W close tab, ⌘E preview, ⌘S export, ⌘1–9 switch tabs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("Open Scratchpad") { pad.showWindow() }
            }
        }
        .formStyle(.grouped)
    }
}
