import AppKit
import Foundation
import Observation
import Security

struct ChatMessage: Identifiable, Equatable {
    enum Role: String { case user, assistant }
    let id = UUID()
    var role: Role
    var text: String
    /// A picture sent with the message (a screenshot, the screen, a copied image).
    var imagePath: String? = nil
    /// Things Claude did on the Mac for this reply.
    var actions: [String] = []
}

/// A conversation with Claude from the island. It talks to the Anthropic API when an API key is
/// saved (streamed, word by word), and otherwise uses Claude Code if it's installed, so people
/// with a Claude subscription need no key at all. Nothing runs until a message is sent.
@Observable
@MainActor
final class ClaudeChat {
    static let shared = ClaudeChat()

    enum Backend: Equatable {
        case api
        case claudeCode(String)
        case unavailable

        var label: String {
            switch self {
            case .api: "Claude · API"
            case .claudeCode: "Claude Code"
            case .unavailable: "Not set up"
            }
        }
    }

    private(set) var messages: [ChatMessage] = []
    private(set) var isReplying = false
    private(set) var hasAPIKey: Bool
    /// A picture that goes with the next message.
    private(set) var attachment: URL?
    private(set) var isCapturingScreen = false
    var errorText: String?
    var draft = ""

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var process: Process?

    /// `defaults write com.sambhavrijal.Pocketknife island.claude.model <id>` picks another model.
    private static var model: String {
        UserDefaults.standard.string(forKey: "island.claude.model") ?? "claude-sonnet-5-5"
    }

    private static var systemPrompt: String {
        """
        You live in the Dynamic Island at the top of the user's Mac screen. Answer briefly and \
        clearly, in plain text: short paragraphs or simple lists, no headings, no tables.

        """ + IslandAgent.instructions
    }

    private init() {
        hasAPIKey = Keychain.read() != nil
    }

    var backend: Backend {
        if hasAPIKey { return .api }
        if let path = Self.claudeCodePath { return .claudeCode(path) }
        return .unavailable
    }

    // MARK: - Key

    func saveKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Keychain.save(trimmed)
        hasAPIKey = Keychain.read() != nil
    }

    func removeKey() {
        Keychain.delete()
        hasAPIKey = false
    }

    // MARK: - Talking

    /// Opens the chat on the island and sends `text`.
    func ask(_ text: String) {
        IslandCenter.shared.expand(panel: .claude)
        send(text)
    }

    func attach(_ url: URL) {
        attachment = url
        errorText = nil
    }

    func clearAttachment() { attachment = nil }

    /// Takes a picture of the screen (the island hides from it) and attaches it, so Claude can
    /// see what you're looking at. Needs Screen Recording permission for Pocketknife.
    func lookAtScreen() {
        guard !isCapturingScreen else { return }
        isCapturingScreen = true
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("island-screen-\(UUID().uuidString).jpg")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-t", "jpg", url.path]
        process.terminationHandler = { _ in
            Task { @MainActor in
                let chat = ClaudeChat.shared
                chat.isCapturingScreen = false
                if FileManager.default.fileExists(atPath: url.path) {
                    chat.attach(url)
                } else {
                    chat.errorText = "Couldn't capture the screen. Allow Pocketknife in Screen Recording settings."
                }
            }
        }
        do { try process.run() } catch {
            isCapturingScreen = false
            errorText = "Couldn't capture the screen."
        }
    }

    func send(_ text: String? = nil) {
        var prompt = (text ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        if prompt.isEmpty, attachment != nil { prompt = "What's this? Tell me what's useful to know." }
        guard !prompt.isEmpty, !isReplying else { return }
        if text == nil { draft = "" }
        errorText = nil
        let continuing = !messages.isEmpty
        let image = attachment
        attachment = nil
        messages.append(ChatMessage(role: .user, text: prompt, imagePath: image?.path))
        let history = messages
        messages.append(ChatMessage(role: .assistant, text: ""))
        isReplying = true

        switch backend {
        case .api:
            task = Task { await self.streamFromAPI(history) }
        case .claudeCode(let path):
            task = Task { await self.runClaudeCode(path, prompt: prompt, image: image, continuing: continuing) }
        case .unavailable:
            fail("Add an API key, or install Claude Code, to chat with Claude.")
        }
    }

    /// Asks about whatever text is on the clipboard.
    func askAboutClipboard(_ instruction: String) {
        guard let clip = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty else {
            errorText = "There's no text on the clipboard."
            return
        }
        send("\(instruction)\n\n\(String(clip.prefix(12_000)))")
    }

    func stop() {
        task?.cancel()
        task = nil
        process?.terminate()
        process = nil
        finish()
    }

    func newChat() {
        stop()
        messages = []
        errorText = nil
    }

    func copyLastReply() {
        guard let reply = messages.last(where: { $0.role == .assistant && !$0.text.isEmpty }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(reply.text, forType: .string)
    }

    // MARK: - Anthropic API

    private func streamFromAPI(_ history: [ChatMessage]) async {
        guard let key = Keychain.read() else { return fail("The API key is missing.") }
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let body: [String: Any] = [
            "model": Self.model,
            "max_tokens": 1500,
            "stream": true,
            "system": Self.systemPrompt,
            "messages": history.map(Self.apiMessage),
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                var data = Data()
                for try await byte in bytes { data.append(byte) }
                return fail(Self.apiError(data) ?? "Claude answered with HTTP \(http.statusCode).")
            }
            for try await line in bytes.lines {
                guard line.hasPrefix("data:") else { continue }
                let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                guard let data = json.data(using: .utf8),
                      let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                switch event["type"] as? String {
                case "content_block_delta":
                    if let delta = event["delta"] as? [String: Any], let text = delta["text"] as? String {
                        appendToReply(text)
                    }
                case "error":
                    return fail(Self.apiError(data) ?? "Claude ran into an error.")
                default:
                    break
                }
            }
            finish()
        } catch {
            if Task.isCancelled { return }
            fail("Couldn't reach Claude. \(error.localizedDescription)")
        }
    }

    private static func apiMessage(_ message: ChatMessage) -> [String: Any] {
        guard let path = message.imagePath, let data = ImageTools.jpeg(URL(fileURLWithPath: path)) else {
            return ["role": message.role.rawValue, "content": message.text]
        }
        return ["role": message.role.rawValue, "content": [
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": data.base64EncodedString()]],
            ["type": "text", "text": message.text],
        ]]
    }

    private static func apiError(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = object["error"] as? [String: Any] else { return nil }
        return error["message"] as? String
    }

    // MARK: - Claude Code

    /// Where Claude Code is installed, if it is.
    static var claudeCodePath: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude",
                          "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func runClaudeCode(_ path: String, prompt: String, image: URL?, continuing: Bool) async {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = support.appendingPathComponent("Pocketknife/Island/Claude", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // A picture goes in the chat's own folder, where Claude Code may read it.
        var prompt = prompt
        var allowRead: [String] = []
        if let image, let data = ImageTools.jpeg(image) {
            let name = "image-\(UUID().uuidString.prefix(8)).jpg"
            if (try? data.write(to: folder.appendingPathComponent(name))) != nil {
                prompt = "Look at the image file ./\(name) first.\n\n" + prompt
                allowRead = ["--allowedTools", "Read"]
            }
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        // Its own folder, so --continue picks up this chat and nothing else.
        process.arguments = (continuing ? ["--continue"] : []) + allowRead + ["-p", Self.systemPrompt + "\n\n" + prompt]
        process.currentDirectoryURL = folder
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (environment["PATH"] ?? "")
        process.environment = environment
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in ClaudeChat.shared.appendToReply(text) }
        }
        self.process = process

        let status: Int32 = await withCheckedContinuation { continuation in
            process.terminationHandler = { finished in continuation.resume(returning: finished.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: -1)
            }
        }
        output.fileHandleForReading.readabilityHandler = nil
        if let rest = try? output.fileHandleForReading.readToEnd(), let text = String(data: rest, encoding: .utf8) {
            appendToReply(text)
        }
        // Output read on the pipe's queue lands a moment later.
        try? await Task.sleep(for: .milliseconds(150))
        guard self.process === process else { return } // stopped or replaced meanwhile
        self.process = nil

        if status == 0 {
            finish()
        } else {
            let detail = (try? errors.fileHandleForReading.readToEnd()).flatMap { String(data: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            fail(detail?.isEmpty == false ? String(detail!.prefix(300)) : "Claude Code stopped (exit \(status)).")
        }
    }

    // MARK: - State

    fileprivate func appendToReply(_ text: String) {
        guard isReplying, let last = messages.indices.last, messages[last].role == .assistant else { return }
        messages[last].text += text
    }

    private func finish() {
        guard isReplying else { return }
        isReplying = false
        if let last = messages.last, last.role == .assistant {
            if last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                messages.removeLast()
            } else {
                var text = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let done = IslandAgent.runActions(in: &text)
                messages[messages.count - 1].text = text.isEmpty ? "Done." : text
                messages[messages.count - 1].actions = done
                announceIfClosed(done.isEmpty ? messages[messages.count - 1].text : done.joined(separator: " · "))
            }
        }
    }

    private func fail(_ message: String) {
        isReplying = false
        if let last = messages.last, last.role == .assistant, last.text.isEmpty { messages.removeLast() }
        errorText = message
    }

    /// A reply that lands while the island is closed shows up as a short live activity.
    private func announceIfClosed(_ reply: String) {
        guard !IslandCenter.shared.isExpanded else { return }
        IslandCenter.shared.show(IslandActivity(
            id: "claude.reply", kind: .inbox, leading: .symbol("sparkle", .orange),
            trailing: .text("Reply", .orange), title: "Claude replied",
            subtitle: String(reply.prefix(140)), isTransient: true,
            actions: [IslandAction(id: "open", title: "Open", symbol: "sparkle", isProminent: true) {
                IslandCenter.shared.expand(panel: .claude)
            }]), seconds: 10)
    }
}

/// The API key, kept in the login keychain.
private enum Keychain {
    static let service = "com.sambhavrijal.Pocketknife.island.claude"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "anthropic-api-key"]
    }

    static func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String) {
        delete()
        var q = query
        q[kSecValueData as String] = Data(key.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
