import AppKit

/// Runs a script in the page a browser is showing, through macOS's own automation. macOS asks once
/// for every browser, and Chrome, Brave, Dia and Safari have a menu switch of their own for it.
enum BrowserLink {
    struct Browser: Sendable, Equatable {
        let id: String, name: String
        /// Where its switch for scripts is. nil: people can't switch it on, so its pages are left to
        /// its own translation and the overlay.
        let menu: String?
        var takesScripts: Bool { menu != nil }
        var isSafari: Bool { id.hasPrefix("com.apple.Safari") }
    }

    enum Failure: Error, Equatable {
        /// macOS: Pocketknife may not control this browser.
        case notAllowed
        /// macOS hasn't asked yet, and only does once someone chose to set it up.
        case notAsked
        /// The browser: scripts from other apps are switched off.
        case scriptsOff
        /// No window, or a page that can't be scripted, like the browser's own settings.
        case noPage
    }

    private static let viewMenu = "View ▸ Developer ▸ Allow JavaScript from Apple Events"
    static let browsers: [Browser] = [
        // Dia 1.63 only takes scripts when it is started with a hidden switch.
        .init(id: "company.thebrowser.dia", name: "Dia", menu: nil),
        .init(id: "com.google.Chrome", name: "Chrome", menu: viewMenu),
        .init(id: "com.brave.Browser", name: "Brave", menu: viewMenu),
        .init(id: "com.microsoft.edgemac", name: "Edge", menu: viewMenu),
        .init(id: "com.vivaldi.Vivaldi", name: "Vivaldi", menu: viewMenu),
        .init(id: "company.thebrowser.Browser", name: "Arc", menu: viewMenu),
        .init(id: "com.apple.Safari", name: "Safari", menu: "Settings ▸ Advanced ▸ Show features for web developers, then Settings ▸ Developer ▸ Allow JavaScript from Apple Events"),
    ]

    static func browser(_ id: String?) -> Browser? { browsers.first { $0.id == id } }

    private static let queue = DispatchQueue(label: "pocketknife.screenTranslate.browser", qos: .userInteractive)

    /// Lets macOS ask, if it hasn't yet. Waits for the answer.
    static func ask(_ browser: Browser) async -> Bool { await permission(for: browser, mayAsk: true) == noErr }

    /// Whether scripts would work now. Never makes macOS ask.
    static func check(_ browser: Browser) async throws {
        switch await permission(for: browser, mayAsk: false) {
        case noErr: _ = try await run("1", in: browser)
        case OSStatus(errAEEventWouldRequireUserConsent): throw Failure.notAsked
        case OSStatus(errAEEventNotPermitted): throw Failure.notAllowed
        default: throw Failure.noPage // it isn't open
        }
    }

    private static func permission(for browser: Browser, mayAsk: Bool) async -> OSStatus {
        await withCheckedContinuation { done in
            // Not on the queue of the scripts: this can wait for as long as the question is open.
            DispatchQueue.global(qos: .userInitiated).async {
                let target = NSAppleEventDescriptor(bundleIdentifier: browser.id)
                done.resume(returning: AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, mayAsk))
            }
        }
    }

    static func run(_ script: String, in browser: Browser) async throws -> String {
        try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result { try send(script, browser) }) }
        }
    }

    private static func send(_ script: String, _ browser: Browser) throws -> String {
        // An event would start a browser that isn't open.
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: browser.id).first else { throw Failure.noPage }
        let target = NSAppleEventDescriptor(processIdentifier: app.processIdentifier)
        let event: NSAppleEventDescriptor
        if browser.isSafari {
            event = .init(eventClass: code("sfri"), eventID: code("dojs"), targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            event.setParam(.init(string: script), forKeyword: keyDirectObject)
            event.setParam(object("docu", form: "indx", .init(int32: 1), in: .null()), forKeyword: code("dcnm"))
        } else {
            event = .init(eventClass: code("CrSu"), eventID: code("ExJa"), targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            let window = object("cwin", form: "indx", .init(int32: 1), in: .null())
            event.setParam(object("prop", form: "prop", .init(typeCode: code("acTa")), in: window), forKeyword: keyDirectObject)
            event.setParam(.init(string: script), forKeyword: code("JvSc"))
        }
        let reply: NSAppleEventDescriptor
        do { reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 3) } catch {
            throw (error as NSError).code == errAEEventNotPermitted ? Failure.notAllowed : Failure.noPage
        }
        if let number = reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value, number != 0 {
            if number == errAEEventNotPermitted { throw Failure.notAllowed }
            let text = reply.paramDescriptor(forKeyword: keyErrorString)?.stringValue ?? ""
            // "Executing JavaScript through AppleScript is turned off…", "You must enable 'Allow JavaScript from Apple Events'…"
            let isOff = text.localizedCaseInsensitiveContains("javascript") && ["turned off", "enable", "requires", "allow"].contains { text.localizedCaseInsensitiveContains($0) }
            throw isOff ? Failure.scriptsOff : Failure.noPage
        }
        guard let answer = reply.paramDescriptor(forKeyword: keyDirectObject)?.stringValue else { throw Failure.noPage }
        return answer
    }

    private static func object(_ kind: String, form: String, _ which: NSAppleEventDescriptor, in container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(.init(typeCode: code(kind)), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(.init(enumCode: code(form)), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(which, forKeyword: AEKeyword(keyAEKeyData))
        record.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        return record.coerce(toDescriptorType: DescType(typeObjectSpecifier)) ?? record
    }

    private static func code(_ text: String) -> FourCharCode { text.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }
}
