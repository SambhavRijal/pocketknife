import AppKit
import SwiftUI

/// Ask Claude without leaving what you're doing: type into the island, read the answer there.
struct ClaudePanel: View {
    @Bindable private var chat = ClaudeChat.shared
    @FocusState private var inputFocused: Bool
    @State private var keyDraft = ""

    var body: some View {
        Group {
            if chat.backend == .unavailable {
                setup
            } else {
                conversation
            }
        }
        .background(IslandKeyFocus())
        .onAppear {
            IslandCenter.shared.holdOpen += 1
            inputFocused = true
        }
        .onDisappear { IslandCenter.shared.holdOpen -= 1 }
        .onExitCommand { IslandCenter.shared.collapse() }
    }

    // MARK: - Conversation

    private var conversation: some View {
        VStack(alignment: .leading, spacing: 10) {
            if chat.messages.isEmpty {
                suggestions
            } else {
                transcript
            }
            if let error = chat.errorText {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .lineLimit(3)
            }
            if let attachment = chat.attachment {
                HStack(spacing: 8) {
                    AttachmentThumb(url: attachment, size: 40)
                    Text("Picture attached · ask anything about it")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer(minLength: 0)
                    IslandIconButton(symbol: "xmark", size: 10, help: "Remove") { chat.clearAttachment() }
                }
            }
            inputRow
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ClaudeMark(size: 26, thinking: false)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ask Claude, or tell it what to do")
                        .font(.system(size: 14, weight: .semibold))
                    Text(chat.backend.label)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    IslandChip(title: chat.isCapturingScreen ? "Looking…" : "Look at my screen", symbol: "eye", prominent: true) {
                        chat.lookAtScreen()
                    }
                    IslandChip(title: "Focus mode", symbol: "leaf.fill") {
                        chat.send("Start a 25 minute focus timer and play my music.")
                    }
                    IslandChip(title: "Explain my clipboard", symbol: "doc.on.clipboard") {
                        chat.askAboutClipboard("Explain this simply:")
                    }
                    IslandChip(title: "Summarise it", symbol: "text.append") {
                        chat.askAboutClipboard("Summarise this in a few bullet points:")
                    }
                    IslandChip(title: "Fix the writing", symbol: "pencil.line") {
                        chat.askAboutClipboard("Fix the grammar and make this read well. Reply with only the new text:")
                    }
                    IslandChip(title: "Translate to English", symbol: "character.bubble") {
                        chat.askAboutClipboard("Translate this to natural English. Reply with only the translation:")
                    }
                }
            }
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(chat.messages) { message in
                        bubble(message).id(message.id)
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 230)
            .onChange(of: chat.messages.last?.text) { _, _ in
                if let last = chat.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder
    private func bubble(_ message: ChatMessage) -> some View {
        switch message.role {
        case .user:
            HStack(alignment: .bottom, spacing: 6) {
                Spacer(minLength: 40)
                if let path = message.imagePath {
                    AttachmentThumb(url: URL(fileURLWithPath: path), size: 44)
                }
                Text(message.text)
                    .font(.system(size: 12.5))
                    .lineLimit(6)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.accentColor))
            }
        case .assistant:
            HStack(alignment: .top, spacing: 8) {
                ClaudeMark(size: 18, thinking: chat.isReplying && message.id == chat.messages.last?.id)
                if message.text.isEmpty {
                    Text("Thinking…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.5))
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Self.styled(IslandAgent.visibleText(message.text)))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.92))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(message.actions, id: \.self) { done in
                            Label(done, systemImage: "checkmark.circle.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.green.opacity(0.14)))
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            TextField("Ask Claude…", text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...4)
                .focused($inputFocused)
                .onSubmit { chat.send() }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.1)))
            if chat.messages.isEmpty == false, chat.attachment == nil {
                IslandIconButton(symbol: "eye", size: 12, help: "Look at my screen") { chat.lookAtScreen() }
            }
            if chat.isReplying {
                circleButton("stop.fill", help: "Stop") { chat.stop() }
            } else {
                circleButton("arrow.up", help: "Send", prominent: !chat.draft.isEmpty) { chat.send() }
            }
            if !chat.messages.isEmpty {
                Menu {
                    Button("Copy Last Reply") { chat.copyLastReply() }
                    Button("New Chat") { chat.newChat() }
                    if chat.hasAPIKey {
                        Divider()
                        Button("Remove API Key") { chat.removeKey() }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }

    private func circleButton(_ symbol: String, help: String, prominent: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(prominent ? Color.accentColor : Color.white.opacity(0.15)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    // MARK: - Setup

    private var setup: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ClaudeMark(size: 30, thinking: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Chat with Claude from the island")
                        .font(.system(size: 14, weight: .semibold))
                    Text("Paste an Anthropic API key, or install Claude Code and it's used automatically.")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                SecureField("sk-ant-…", text: $keyDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, design: .monospaced))
                    .focused($inputFocused)
                    .onSubmit { save() }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.1)))
                IslandChip(title: "Save", symbol: "key.fill", prominent: true) { save() }
            }
            Button("Get a key at console.anthropic.com") {
                if let url = URL(string: "https://console.anthropic.com/settings/keys") { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.accentColor)
            Text("The key is kept in your keychain.")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.4))
        }
    }

    private func save() {
        chat.saveKey(keyDraft)
        keyDraft = ""
        inputFocused = true
    }

    /// Light Markdown (bold, italics, code) without headings or tables.
    private static func styled(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

/// A small rounded preview of an attached picture.
struct AttachmentThumb: View {
    let url: URL
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Color.white.opacity(0.1)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.2)))
        .task(id: url) { image = ImageTools.thumbnail(url, maxPixel: Int(size * 3)) }
    }
}

/// Claude's mark: an orange spark that turns slowly while a reply is being written.
struct ClaudeMark: View {
    let size: CGFloat
    let thinking: Bool
    @State private var spin = false

    var body: some View {
        Image(systemName: "sparkle")
            .font(.system(size: size * 0.6, weight: .bold))
            .foregroundStyle(Color(red: 0.85, green: 0.47, blue: 0.34))
            .frame(width: size, height: size)
            .background(Circle().fill(Color(red: 0.85, green: 0.47, blue: 0.34).opacity(0.18)))
            .rotationEffect(.degrees(spin ? 360 : 0))
            .animation(thinking ? .linear(duration: 2.4).repeatForever(autoreverses: false) : .default, value: spin)
            .onAppear { spin = thinking }
            .onChange(of: thinking) { _, now in spin = now }
    }
}

/// Lets the island's panel take keyboard focus while a text field is showing, and gives it back
/// when it goes away. The panel stays non-activating, so the app you were in stays in front.
struct IslandKeyFocus: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { FocusView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class FocusView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let panel = window as? IslandPanel else { return }
            panel.keyHolders += 1
            panel.makeKey()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil, let panel = window as? IslandPanel {
                // Another text field may already be showing (switching panels): only the last one gives focus back.
                panel.keyHolders = max(0, panel.keyHolders - 1)
                if panel.keyHolders == 0 { panel.resignKey() }
            }
            super.viewWillMove(toWindow: newWindow)
        }
    }
}
