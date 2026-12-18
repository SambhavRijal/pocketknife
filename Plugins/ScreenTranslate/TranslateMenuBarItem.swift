import AppKit
import PocketknifeKit

/// Screen Translate's own menu bar icon, next to Pocketknife's (Settings ▸ Screen Translate ▸
/// Show in menu bar). Click: translate the screen, or put the original back.
/// Right-click: Live mode, language and settings.
@MainActor
final class TranslateMenuBarItem: NSObject {
    static let shared = TranslateMenuBarItem()

    private var item: NSStatusItem?

    /// Shows or hides the item to match the setting.
    func sync() {
        if ScreenTranslateSettings.shared.showInMenuBar {
            install()
        } else {
            remove()
        }
    }

    func remove() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    private func install() {
        guard item == nil else { return refresh() }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "pocketknife.pin.screenTranslate"
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        self.item = item
        refresh()
    }

    func refresh() {
        guard let button = item?.button else { return }
        let active = ScreenTranslator.shared.isActive
        let image = NSImage(systemSymbolName: "translate", accessibilityDescription: "Screen Translate")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: active ? .bold : .regular))
        image?.isTemplate = true
        button.image = image
        button.contentTintColor = active ? .controlAccentColor : nil
        button.toolTip = active ? "Show the original · Screen Translate" : "Translate the screen · Pocketknife"
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if isRightClick {
            showMenu(from: sender)
        } else if event?.modifierFlags.contains(.option) == true {
            run(live: true) // ⌥-click: Live, whatever the default
        } else {
            run(live: nil)
        }
    }

    private func run(live: Bool?) {
        if ScreenTranslator.shared.isActive {
            ScreenTranslator.shared.dismiss()
            return
        }
        Task {
            guard await Permissions.shared.ensure([.screenRecording], for: .screenTranslate) else { return }
            ScreenTranslator.shared.toggle(live: live)
        }
    }

    // MARK: Menu

    private func showMenu(from button: NSStatusBarButton) {
        let settings = ScreenTranslateSettings.shared
        let menu = NSMenu()

        let active = ScreenTranslator.shared.isActive
        menu.addItem(entry(active ? "Show Original" : "Translate Screen", #selector(translateOnce)))
        if !active {
            menu.addItem(entry("Translate Live", #selector(translateLive)))
        }
        menu.addItem(.separator())

        let mode = NSMenuItem(title: "Click Translates", action: nil, keyEquivalent: "")
        let modeMenu = NSMenu()
        for option in ScreenTranslateSettings.Mode.allCases {
            let item = entry(option == .snapshot ? "Once (Snapshot)" : "Continuously (Live)", #selector(pickMode(_:)))
            item.representedObject = option.rawValue
            item.state = settings.mode == option ? .on : .off
            modeMenu.addItem(item)
        }
        mode.submenu = modeMenu
        menu.addItem(mode)

        let into = NSMenuItem(title: "Translate Into", action: nil, keyEquivalent: "")
        let intoMenu = NSMenu()
        for language in ScreenTranslateSettings.languages {
            let item = entry(language.name, #selector(pickTarget(_:)))
            item.representedObject = language.id
            item.state = settings.targetLanguage == language.id ? .on : .off
            intoMenu.addItem(item)
        }
        into.submenu = intoMenu
        menu.addItem(into)

        menu.addItem(.separator())
        menu.addItem(entry("Screen Translate Settings…", #selector(openSettings)))
        menu.addItem(entry("Hide from Menu Bar", #selector(hide)))

        item?.menu = menu
        button.performClick(nil) // opens the menu under the item
        item?.menu = nil // so the next left click translates instead
    }

    private func entry(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func translateOnce() { run(live: ScreenTranslator.shared.isActive ? nil : false) }
    @objc private func translateLive() { run(live: true) }

    @objc private func pickMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = ScreenTranslateSettings.Mode(rawValue: raw) {
            ScreenTranslateSettings.shared.mode = mode
        }
    }

    @objc private func pickTarget(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String {
            ScreenTranslateSettings.shared.targetLanguage = id
        }
    }

    @objc private func openSettings() {
        PocketknifeHost.openSettings(.screenTranslate)
    }

    @objc private func hide() {
        ScreenTranslateSettings.shared.showInMenuBar = false
    }
}
