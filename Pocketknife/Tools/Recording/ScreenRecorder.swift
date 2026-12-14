import AppKit
import AVFoundation
import KeyboardShortcuts
import Observation
import ScreenCaptureKit
import PocketknifeKit

extension KeyboardShortcuts.Name {
    /// Start / stop a screen recording. No default.
    static let screenRecording = Self("screenRecording")
}

enum RecordingSource: String, CaseIterable, Identifiable {
    case display, window, region

    var id: String { rawValue }

    var title: String {
        switch self {
        case .display: "Display"
        case .window: "Window"
        case .region: "Region"
        }
    }

    var symbol: String {
        switch self {
        case .display: "display"
        case .window: "macwindow"
        case .region: "rectangle.dashed"
        }
    }
}

enum RecordingCodec: String, CaseIterable, Identifiable {
    case h264, hevc

    var id: String { rawValue }

    var title: String {
        switch self {
        case .h264: "H.264"
        case .hevc: "HEVC"
        }
    }

    var help: String {
        switch self {
        case .h264: "Plays everywhere. Larger files."
        case .hevc: "About half the size at the same quality. Plays on recent Macs, iPhones and browsers."
        }
    }
}

/// Records the screen, a window or a region to a .mov in the screenshot folder.
///
/// Flow: pick the target → optional 3-2-1 countdown → record (floating Stop pill, `isRecording`
/// for the menu bar dot) → stop → file saved, toast with Reveal / Copy.
@Observable
@MainActor
final class ScreenRecorder {
    static let shared = ScreenRecorder()

    enum Phase: Equatable {
        case idle
        case preparing
        case countdown(Int)
        case recording
        case saving
    }

    struct WindowChoice: Identifiable, Hashable {
        let id: CGWindowID
        let title: String
        let appName: String
        let bundleID: String?
    }

    private enum Keys {
        static let source = "screenRecording.source"
        static let frameRate = "screenRecording.frameRate"
        static let codec = "screenRecording.codec"
        static let cursor = "screenRecording.showsCursor"
        static let clicks = "screenRecording.showsClicks"
        static let systemAudio = "screenRecording.systemAudio"
        static let microphone = "screenRecording.microphone"
        static let countdown = "screenRecording.countdown"
        static let recents = "screenRecording.recents"
    }

    // MARK: State

    private(set) var phase: Phase = .idle
    /// True while frames are being written. Use it for the red dot in the menu bar.
    var isRecording: Bool { phase == .recording }
    /// Anything in progress (selecting, counting down, recording, saving).
    var isBusy: Bool { phase != .idle }
    /// Seconds recorded so far (updates a few times a second while recording).
    private(set) var elapsed: TimeInterval = 0

    var elapsedText: String { Self.format(elapsed) }

    /// On-screen windows for the Window source, refreshed by `refreshWindows()`.
    private(set) var windows: [WindowChoice] = []
    var selectedWindowID: CGWindowID?

    private(set) var recentRecordings: [URL] = []

    // MARK: Options (persisted)

    var source: RecordingSource {
        didSet { UserDefaults.standard.set(source.rawValue, forKey: Keys.source) }
    }
    var frameRate: Int {
        didSet { UserDefaults.standard.set(frameRate, forKey: Keys.frameRate) }
    }
    var codec: RecordingCodec {
        didSet { UserDefaults.standard.set(codec.rawValue, forKey: Keys.codec) }
    }
    var showsCursor: Bool {
        didSet { UserDefaults.standard.set(showsCursor, forKey: Keys.cursor) }
    }
    /// macOS 15+ only (ScreenCaptureKit draws a ring on each click).
    var showsClicks: Bool {
        didSet { UserDefaults.standard.set(showsClicks, forKey: Keys.clicks) }
    }
    var capturesSystemAudio: Bool {
        didSet { UserDefaults.standard.set(capturesSystemAudio, forKey: Keys.systemAudio) }
    }
    var capturesMicrophone: Bool {
        didSet { UserDefaults.standard.set(capturesMicrophone, forKey: Keys.microphone) }
    }
    var usesCountdown: Bool {
        didSet { UserDefaults.standard.set(usesCountdown, forKey: Keys.countdown) }
    }

    static var supportsClickHighlights: Bool {
        if #available(macOS 15.0, *) { return true }
        return false
    }

    // MARK: Private

    @ObservationIgnored private var session: RecordingSession?
    @ObservationIgnored private var startDate: Date?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var cancelRequested = false
    @ObservationIgnored private var hotkeyRegistered = false
    @ObservationIgnored private let countdown = RecordingCountdown()
    @ObservationIgnored private let controls = RecordingControls()
    @ObservationIgnored private let regionFrame = RecordingRegionFrame()

    private init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: [
            Keys.frameRate: 30,
            Keys.cursor: true,
            Keys.clicks: false,
            Keys.systemAudio: false,
            Keys.microphone: false,
            Keys.countdown: true,
        ])
        source = RecordingSource(rawValue: defaults.string(forKey: Keys.source) ?? "") ?? .display
        frameRate = defaults.integer(forKey: Keys.frameRate) == 60 ? 60 : 30
        codec = RecordingCodec(rawValue: defaults.string(forKey: Keys.codec) ?? "") ?? .h264
        showsCursor = defaults.bool(forKey: Keys.cursor)
        showsClicks = defaults.bool(forKey: Keys.clicks)
        capturesSystemAudio = defaults.bool(forKey: Keys.systemAudio)
        capturesMicrophone = defaults.bool(forKey: Keys.microphone)
        usesCountdown = defaults.bool(forKey: Keys.countdown)
        loadRecents()
    }

    // MARK: Lifecycle hooks

    /// Call once at launch: hooks up the global start/stop shortcut (`.screenRecording`).
    func setUp() {
        guard !hotkeyRegistered else { return }
        hotkeyRegistered = true
        KeyboardShortcuts.onKeyUp(for: .screenRecording) {
            Task { @MainActor in
                ScreenRecorder.shared.toggle()
            }
        }
    }

    /// Call from `applicationShouldTerminate`: if a recording is running it is saved first.
    /// Returns `.terminateLater` and replies to the app when done; otherwise `.terminateNow`.
    func handleTermination() -> NSApplication.TerminateReply {
        switch phase {
        case .recording, .saving:
            Task {
                if phase == .recording { await finish() }
                while phase == .saving { try? await Task.sleep(for: .milliseconds(100)) }
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        case .countdown, .preparing:
            cancelRequested = true
            session?.discard()
            return .terminateNow
        case .idle:
            return .terminateNow
        }
    }

    // MARK: Start / stop

    func toggle() {
        switch phase {
        case .idle: start()
        default: stop()
        }
    }

    func start() {
        guard phase == .idle else { return }
        cancelRequested = false
        phase = .preparing
        Task { await begin() }
    }

    /// Stops a recording (or cancels one that hasn't started yet).
    func stop() {
        switch phase {
        case .preparing, .countdown:
            cancelRequested = true
        case .recording:
            Task { await finish() }
        case .idle, .saving:
            break
        }
    }

    private func begin() async {
        MenuBarPopover.dismiss()

        guard await ensureScreenRecordingAccess() else {
            phase = .idle
            return
        }

        var useMicrophone = capturesMicrophone
        if useMicrophone, !(await ensureMicrophoneAccess()) {
            useMicrophone = false
            Toast.shared.show("Recording without microphone", message: "Allow Pocketknife in System Settings ▸ Privacy & Security ▸ Microphone.", symbol: "mic.slash.fill")
        }

        // Region: let the user drag first, before anything else appears.
        var region: RegionSelector.Selection?
        if source == .region {
            // Give the popover a moment to close.
            try? await Task.sleep(for: .milliseconds(150))
            region = await RegionSelector.select()
            guard region != nil, !cancelRequested else {
                phase = .idle
                return
            }
        }

        do {
            let target = try await makeTarget(region: region)
            let configuration = makeConfiguration(for: target, microphone: useMicrophone)
            let url = Self.nextRecordingURL()
            let options = RecordingSession.Options(
                codec: codec,
                frameRate: frameRate,
                systemAudio: capturesSystemAudio,
                microphone: useMicrophone
            )
            let session = try RecordingSession(
                url: url,
                filter: target.filter,
                configuration: configuration,
                pixelSize: target.pixelSize,
                options: options
            )
            session.onStreamStopped = { error in
                Task { @MainActor in
                    let recorder = ScreenRecorder.shared
                    guard recorder.phase == .recording else { return }
                    await recorder.finish(stoppedBySystem: error)
                }
            }
            self.session = session

            if usesCountdown {
                for number in stride(from: 3, through: 1, by: -1) {
                    guard !cancelRequested else { break }
                    phase = .countdown(number)
                    countdown.show(number, on: target.screen) { [weak self] in
                        self?.cancelRequested = true
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
                countdown.hide()
            }

            guard !cancelRequested else {
                session.discard()
                self.session = nil
                phase = .idle
                return
            }

            try await session.start()

            startDate = Date()
            elapsed = 0
            phase = .recording
            startTicking()
            controls.show(on: target.screen)
            if let region {
                regionFrame.show(around: region.rect)
            }
        } catch {
            countdown.hide()
            session?.discard()
            session = nil
            phase = .idle
            Toast.shared.show("Couldn't start recording", message: error.localizedDescription, symbol: "exclamationmark.triangle.fill")
        }
    }

    private func finish(stoppedBySystem: Error? = nil) async {
        guard phase == .recording, let session else { return }
        phase = .saving
        tickTask?.cancel()
        tickTask = nil
        controls.hide()
        regionFrame.hide()

        do {
            let url = try await session.stop()
            addRecent(url)
            let size = Self.fileSize(url).map { " · \($0)" } ?? ""
            FileResultToast.shared.show(
                "Recording saved",
                message: "\(url.lastPathComponent)\n\(Self.format(elapsed))\(size)",
                symbol: "record.circle.fill",
                color: .red,
                urls: [url]
            )
        } catch {
            Toast.shared.show("Recording failed", message: error.localizedDescription, symbol: "exclamationmark.triangle.fill")
        }
        self.session = nil
        startDate = nil
        phase = .idle
    }

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, let start = self.startDate else { return }
                self.elapsed = Date().timeIntervalSince(start)
            }
        }
    }

    // MARK: Targets

    private struct Target {
        let filter: SCContentFilter
        let screen: NSScreen
        /// Output size in pixels (even numbers).
        let pixelSize: CGSize
        /// For a region: the part of the display to capture, in display points (top-left origin).
        let sourceRect: CGRect?
    }

    private func makeTarget(region: RegionSelector.Selection?) async throws -> Target {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }

        switch source {
        case .display, .region:
            let screen = region?.screen ?? Self.screenUnderMouse()
            guard let displayID = Self.displayID(of: screen),
                  let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw RecorderError.displayNotFound
            }
            // Leave Pocketknife's own windows (countdown, Stop pill, toasts) out of the video.
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let scale = screen.backingScaleFactor
            if let region {
                let local = CGRect(
                    x: region.rect.minX - screen.frame.minX,
                    y: screen.frame.maxY - region.rect.maxY,
                    width: region.rect.width,
                    height: region.rect.height
                ).integral
                let size = fitted(CGSize(width: local.width * scale, height: local.height * scale))
                return Target(filter: filter, screen: screen, pixelSize: size, sourceRect: local)
            } else {
                let size = fitted(CGSize(width: CGFloat(display.width) * scale, height: CGFloat(display.height) * scale))
                return Target(filter: filter, screen: screen, pixelSize: size, sourceRect: nil)
            }

        case .window:
            let candidates = content.windows.filter { Self.isRecordable($0, ownPID: ownPID) }
            var window = candidates.first { $0.windowID == selectedWindowID }
            if window == nil {
                // Nothing picked (e.g. started from the shortcut): use the frontmost app's window.
                let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
                window = candidates.first { $0.owningApplication?.processID == frontPID } ?? candidates.first
            }
            guard let window else { throw RecorderError.windowNotFound }

            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            let rect = filter.contentRect
            let size = fitted(CGSize(width: rect.width * scale, height: rect.height * scale))
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            // SCWindow.frame is top-left based; NSScreen frames are bottom-left based.
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            let flipped = CGPoint(x: center.x, y: primaryHeight - center.y)
            let screen = NSScreen.screens.first { $0.frame.contains(flipped) } ?? Self.screenUnderMouse()
            return Target(filter: filter, screen: screen, pixelSize: size, sourceRect: nil)
        }
    }

    /// Even dimensions (needed by the encoders), and within H.264's 4096-pixel limit.
    private func fitted(_ size: CGSize) -> CGSize {
        var width = max(size.width, 2)
        var height = max(size.height, 2)
        let limit: CGFloat = codec == .h264 ? 4096 : 8192
        let longest = max(width, height)
        if longest > limit {
            width *= limit / longest
            height *= limit / longest
        }
        func even(_ value: CGFloat) -> CGFloat { CGFloat(max(2, Int(value.rounded()) & ~1)) }
        return CGSize(width: even(width), height: even(height))
    }

    private func makeConfiguration(for target: Target, microphone: Bool) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = Int(target.pixelSize.width)
        configuration.height = Int(target.pixelSize.height)
        if let sourceRect = target.sourceRect {
            configuration.sourceRect = sourceRect
        }
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(frameRate))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.queueDepth = 6
        configuration.showsCursor = showsCursor
        configuration.ignoreShadowsSingleWindow = true

        if capturesSystemAudio {
            configuration.capturesAudio = true
            configuration.sampleRate = 48_000
            configuration.channelCount = 2
            configuration.excludesCurrentProcessAudio = true
        }

        if #available(macOS 15.0, *) {
            configuration.showMouseClicks = showsCursor && showsClicks
            if microphone {
                configuration.captureMicrophone = true
            }
        }
        return configuration
    }

    // MARK: Windows

    /// Re-reads the list of windows that can be recorded (call when the Window source is shown).
    func refreshWindows() async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else {
            windows = []
            return
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        windows = content.windows
            .filter { Self.isRecordable($0, ownPID: ownPID) }
            .map { window in
                let app = window.owningApplication
                let title = window.title?.trimmingCharacters(in: .whitespaces) ?? ""
                return WindowChoice(
                    id: window.windowID,
                    title: title.isEmpty ? (app?.applicationName ?? "Window") : title,
                    appName: app?.applicationName ?? "",
                    bundleID: app?.bundleIdentifier
                )
            }
        if let selectedWindowID, !windows.contains(where: { $0.id == selectedWindowID }) {
            self.selectedWindowID = nil
        }
    }

    private static func isRecordable(_ window: SCWindow, ownPID: pid_t) -> Bool {
        guard window.windowLayer == 0,
              window.isOnScreen,
              window.frame.width >= 60, window.frame.height >= 40,
              let app = window.owningApplication,
              app.processID != ownPID,
              !app.applicationName.isEmpty else { return false }
        return true
    }

    // MARK: Permissions

    private func ensureScreenRecordingAccess() async -> Bool {
        let permissions = Permissions.shared
        permissions.refresh()
        if permissions.isGranted(.screenRecording) { return true }
        // The quick check can lag behind; a real query is the true test.
        if (try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)) != nil {
            return true
        }

        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Screen Recording needs permission"
        alert.informativeText = "Turn on Pocketknife in System Settings ▸ Privacy & Security ▸ Screen & System Audio Recording, then quit and reopen Pocketknife."
        alert.icon = NSImage(systemSymbolName: Permission.screenRecording.symbol, accessibilityDescription: nil)
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Not Now")
        if alert.runModal() == .alertFirstButtonReturn {
            await permissions.request(.screenRecording)
        }
        return false
    }

    private func ensureMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            NSApp.activate()
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    // MARK: Files

    /// "Screen Recording 2026-11-18 at 14.05.09.mov" in the screenshot folder (default Desktop).
    private static func nextRecordingURL() -> URL {
        let folder = ScreenshotLibrary.screenshotFolder()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "Screen Recording \(formatter.string(from: Date()))"
        var url = folder.appendingPathComponent(base).appendingPathExtension("mov")
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(counter)").appendingPathExtension("mov")
            counter += 1
        }
        return url
    }

    private func loadRecents() {
        let paths = UserDefaults.standard.stringArray(forKey: Keys.recents) ?? []
        recentRecordings = paths
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Drops recordings that were moved or deleted since.
    func refreshRecents() {
        loadRecents()
    }

    private func addRecent(_ url: URL) {
        var list = recentRecordings.filter { $0 != url }
        list.insert(url, at: 0)
        recentRecordings = Array(list.prefix(3))
        UserDefaults.standard.set(recentRecordings.map(\.path), forKey: Keys.recents)
    }

    // MARK: Helpers

    static func format(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%02d:%02d", minutes, secs)
    }

    static func fileSize(_ url: URL) -> String? {
        guard let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private static func screenUnderMouse() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    enum RecorderError: LocalizedError {
        case displayNotFound
        case windowNotFound

        var errorDescription: String? {
            switch self {
            case .displayNotFound: "Couldn't find that display."
            case .windowNotFound: "Couldn't find a window to record. Pick one in Pocketknife first."
            }
        }
    }
}
