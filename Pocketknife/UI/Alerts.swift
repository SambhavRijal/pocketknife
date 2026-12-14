import AppKit
import PocketknifeKit

@MainActor
enum Alerts {
    /// Shows a modal alert in front of everything and returns the index of the clicked button.
    @discardableResult
    static func show(
        _ title: String,
        message: String,
        buttons: [String] = ["OK"],
        style: NSAlert.Style = .informational,
        symbol: String? = nil
    ) -> Int {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = style
        if let symbol {
            alert.icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        for button in buttons {
            alert.addButton(withTitle: button)
        }
        let response = alert.runModal()
        return response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }
}
