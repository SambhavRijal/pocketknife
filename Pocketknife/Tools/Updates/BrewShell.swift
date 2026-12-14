import Foundation
import PocketknifeKit

/// Runs command-line tools (brew, mas) off the main thread, streaming their output line by line.
///
/// Every call starts a fresh `Process` with stdin closed (so nothing can wait on a prompt) and
/// reads stdout and stderr until both reach end-of-file. Pass a `BrewShell.Handle` to be able
/// to cancel: it sends SIGINT first (brew tidies up on that) and SIGTERM a few seconds later.
enum BrewShell {
    enum Stream: Sendable {
        case stdout, stderr
    }

    struct Result: Sendable {
        var status: Int32
        var stdout: Data
        var stderr: String
        var wasCancelled: Bool

        var succeeded: Bool { status == 0 && !wasCancelled }
        var output: String { String(decoding: stdout, as: UTF8.self) }
        /// Both streams, for scanning summaries such as "freed approximately 1.2GB".
        var combinedText: String { output + "\n" + stderr }

        /// A short explanation for a failed run, e.g. the first "Error:" line.
        var failureSummary: String {
            if wasCancelled { return "Cancelled" }
            let lines = (stderr + "\n" + output)
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if let error = lines.first(where: { $0.hasPrefix("Error") }) { return error }
            return lines.last ?? "Exited with status \(status)"
        }
    }

    /// Lets a caller stop a running command.
    final class Handle: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        init() {}

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let process = self.process
            lock.unlock()

            guard let process, process.isRunning else { return }
            process.interrupt()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
                if process.isRunning { process.terminate() }
            }
        }

        /// Records the process; returns false if the caller already cancelled.
        fileprivate func attach(_ process: Process) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            self.process = process
            return !cancelled
        }
    }

    // MARK: Locating tools

    static let brewCandidates = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
    static let masCandidates = ["/opt/homebrew/bin/mas", "/usr/local/bin/mas"]

    /// `brew`, if Homebrew is installed in one of its standard prefixes.
    static var brewURL: URL? { firstExecutable(brewCandidates) }
    /// The `mas` Mac App Store CLI, if installed.
    static var masURL: URL? { firstExecutable(masCandidates) }

    private static func firstExecutable(_ paths: [String]) -> URL? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    /// The environment to run brew (or a tool installed by it) in.
    /// `readOnly` stops brew from auto-updating before a query.
    static func environment(for executable: URL, readOnly: Bool) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let bin = executable.deletingLastPathComponent()
        let sbin = bin.deletingLastPathComponent().appendingPathComponent("sbin")

        var seen = Set<String>()
        var path: [String] = []
        let inherited = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        for entry in [bin.path, sbin.path, "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"] + inherited
        where !entry.isEmpty && !seen.contains(entry) {
            seen.insert(entry)
            path.append(entry)
        }
        env["PATH"] = path.joined(separator: ":")

        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        env["HOMEBREW_NO_COLOR"] = "1"
        env["HOMEBREW_NO_EMOJI"] = "1"
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        if readOnly {
            env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        }
        if env["LANG"] == nil {
            env["LANG"] = "en_US.UTF-8"
        }
        if env["HOME"] == nil {
            env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        }
        return env
    }

    // MARK: Running

    /// Runs `executable` with `arguments` and waits for it to exit without blocking the caller's thread.
    /// `onLine` (if given) is called on a background thread for each non-empty output line,
    /// with terminal escape codes removed.
    static func run(
        _ executable: URL,
        _ arguments: [String],
        environment: [String: String]? = nil,
        handle: Handle? = nil,
        onLine: (@Sendable (String, Stream) -> Void)? = nil
    ) async -> Result {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = runBlocking(executable, arguments, environment: environment, handle: handle, onLine: onLine)
                continuation.resume(returning: result)
            }
        }
    }

    /// Runs `brew` with the standard environment. Returns nil when Homebrew isn't installed.
    static func brew(
        _ arguments: [String],
        readOnly: Bool,
        handle: Handle? = nil,
        onLine: (@Sendable (String, Stream) -> Void)? = nil
    ) async -> Result? {
        guard let brew = brewURL else { return nil }
        return await run(brew, arguments, environment: environment(for: brew, readOnly: readOnly), handle: handle, onLine: onLine)
    }

    private final class DataBox: @unchecked Sendable {
        var data = Data()
    }

    private static func runBlocking(
        _ executable: URL,
        _ arguments: [String],
        environment: [String: String]?,
        handle: Handle?,
        onLine: (@Sendable (String, Stream) -> Void)?
    ) -> Result {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        if let handle, !handle.attach(process) {
            return Result(status: -1, stdout: Data(), stderr: "", wasCancelled: true)
        }

        do {
            try process.run()
        } catch {
            return Result(status: -1, stdout: Data(), stderr: error.localizedDescription, wasCancelled: false)
        }

        // Read stderr on another thread so neither pipe can fill up and stall the child.
        let errBox = DataBox()
        let group = DispatchGroup()
        let errReader = errPipe.fileHandleForReading
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = drain(errReader, stream: .stderr, onLine: onLine)
            group.leave()
        }
        let outData = drain(outPipe.fileHandleForReading, stream: .stdout, onLine: onLine)
        group.wait()
        process.waitUntilExit()

        return Result(
            status: process.terminationStatus,
            stdout: outData,
            stderr: String(decoding: errBox.data, as: UTF8.self),
            wasCancelled: handle?.isCancelled ?? false
        )
    }

    /// Reads until end-of-file, reporting complete lines (split on \n or \r) as they arrive.
    private static func drain(_ reader: FileHandle, stream: Stream, onLine: (@Sendable (String, Stream) -> Void)?) -> Data {
        var all = Data()
        var pending = Data()
        while true {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            all.append(chunk)
            guard let onLine else { continue }
            pending.append(chunk)
            while let index = pending.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                let line = cleanLine(Data(pending[pending.startIndex..<index]))
                pending.removeSubrange(pending.startIndex...index)
                if !line.isEmpty { onLine(line, stream) }
            }
        }
        if let onLine, !pending.isEmpty {
            let line = cleanLine(pending)
            if !line.isEmpty { onLine(line, stream) }
        }
        try? reader.close()
        return all
    }

    private static func cleanLine(_ data: Data) -> String {
        stripEscapes(String(decoding: data, as: UTF8.self))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Removes ANSI colour / cursor escape sequences.
    static func stripEscapes(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        return text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
    }
}

// MARK: - Version comparison

/// Compares version strings component by component ("1.10.2" > "1.9", "2.0" == "2").
/// Each component's leading digits are compared as numbers; anything else is ignored.
enum UpdateVersion {
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = components(lhs)
        let b = components(rhs)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x < y { return .orderedAscending }
            if x > y { return .orderedDescending }
        }
        return .orderedSame
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        compare(candidate, current) == .orderedDescending
    }

    private static func components(_ version: String) -> [Int] {
        version
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { part in Int(part.prefix(while: \.isNumber).prefix(18)) ?? 0 }
    }

    /// Homebrew cask versions can carry a build after a comma ("1.2.3,4567"); this keeps the first part.
    static func caskDisplayVersion(_ version: String) -> String {
        String(version.split(separator: ",", maxSplits: 1).first ?? Substring(version))
    }
}
