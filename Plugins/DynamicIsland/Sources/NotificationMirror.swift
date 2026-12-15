import AppKit
import ApplicationServices
import Observation

/// Mirrors notification banners in the island (beta). Reads the banner's text through
/// Accessibility when Notification Center shows one; nothing is stored or sent anywhere.
/// The system banner still appears too: macOS gives no way to hide it.
@Observable
@MainActor
final class NotificationMirror: IslandSource {
    static let shared = NotificationMirror()

    let name = "Notifications"
    private(set) var status: SourceStatus = .off

    @ObservationIgnored private var observer: AXObserver?
    @ObservationIgnored private var appElement: AXUIElement?
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var recent: [String: Date] = [:]
    @ObservationIgnored private var launchObserver: NSObjectProtocol?

    private static let bundleID = "com.apple.notificationcenterui"

    private init() {}

    func start() {
        guard observer == nil else { return }
        guard AXIsProcessTrusted() else {
            status = .needsPermission("Accessibility")
            return
        }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first else {
            status = .unavailable("Notification Center isn't running")
            watchForRelaunch()
            return
        }
        var newObserver: AXObserver?
        let callback: AXObserverCallback = { _, _, _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { NotificationMirror.shared.scheduleRead() }
            }
        }
        guard AXObserverCreate(app.processIdentifier, callback, &newObserver) == .success, let newObserver else {
            status = .unavailable("Couldn't watch Notification Center")
            return
        }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        for notification in [kAXWindowCreatedNotification, kAXCreatedNotification] {
            AXObserverAddNotification(newObserver, element, notification as CFString, nil)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .defaultMode)
        observer = newObserver
        appElement = element
        watchForRelaunch()
        status = .running
    }

    func stop() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        appElement = nil
        readTask?.cancel()
        if let launchObserver { NSWorkspace.shared.notificationCenter.removeObserver(launchObserver) }
        launchObserver = nil
        recent = [:]
        status = .off
        IslandCenter.shared.end(kind: .notification)
    }

    /// Notification Center restarts now and then; follow it.
    private func watchForRelaunch() {
        guard launchObserver == nil else { return }
        launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == NotificationMirror.bundleID else { return }
            MainActor.assumeIsolated {
                let mirror = NotificationMirror.shared
                guard mirror.status != .off else { return }
                mirror.stop()
                mirror.start()
            }
        }
    }

    private func scheduleRead() {
        readTask?.cancel()
        readTask = Task { @MainActor in
            // Let the banner finish appearing so its text is there.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            NotificationMirror.shared.readBanner()
        }
    }

    private func readBanner() {
        guard let appElement else { return }
        var windowsValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsValue) == .success,
              let windows = windowsValue as? [AXUIElement] else { return }
        var texts: [String] = []
        for window in windows { Self.collectTexts(window, into: &texts, depth: 0) }
        // Lots of text means the Notification Center panel is open, not a banner.
        guard !texts.isEmpty, texts.count <= 8 else { return }

        let options = IslandSettings.shared.config.notifications
        let joined = texts.joined(separator: " ")
        var matchedApp: NSRunningApplication?
        if !options.allowedApps.isEmpty {
            guard options.allowedApps.contains(where: { joined.localizedCaseInsensitiveContains($0) }) else { return }
        }
        matchedApp = NSWorkspace.shared.runningApplications.first { app in
            guard let name = app.localizedName, name.count > 2, app.activationPolicy == .regular else { return false }
            return texts.first == name || joined.hasPrefix(name)
        }

        let key = joined
        let now = Date()
        recent = recent.filter { now.timeIntervalSince($0.value) < 15 }
        guard recent[key] == nil else { return }
        recent[key] = now

        var lines = texts
        if let name = matchedApp?.localizedName, lines.first == name { lines.removeFirst() }
        let title = lines.first ?? matchedApp?.localizedName ?? "Notification"
        let body = options.showText ? lines.dropFirst().joined(separator: " ") : nil
        let leading: IslandGlyph = matchedApp?.bundleIdentifier.map { IslandGlyph.appIcon($0) } ?? IslandGlyph.symbol("bell.badge.fill", .red)
        IslandCenter.shared.show(IslandActivity(
            id: "notification", kind: .notification, leading: leading, trailing: .dot(.red),
            title: options.showText ? title : (matchedApp?.localizedName ?? "Notification"),
            subtitle: body?.isEmpty == false ? body : nil,
            actions: matchedApp.map { app in
                [IslandAction(id: "open", title: "Open", symbol: "arrow.up.right") {
                    app.activate()
                    IslandCenter.shared.end(id: "notification")
                }]
            } ?? []))
    }

    private static func collectTexts(_ element: AXUIElement, into texts: inout [String], depth: Int) {
        guard depth < 10, texts.count < 20 else { return }
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        if (role as? String) == (kAXStaticTextRole as String) {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
               let string = value as? String {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { texts.append(trimmed) }
            }
        }
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
              let list = children as? [AXUIElement] else { return }
        for child in list { collectTexts(child, into: &texts, depth: depth + 1) }
    }
}
