import AppKit
import PocketknifeKit

/// Grab Text: select a region → capture → OCR → clipboard. Offers QR/barcode contents too.
@MainActor
enum GrabText {
    static func run() async {
        guard let selection = await RegionSelector.select() else { return }

        do {
            let image = try await ScreenCapture.capture(selection.rect, on: selection.screen)
            let result = try await TextRecognizer.recognize(image)

            if !result.text.isEmpty {
                copy(result.text)
                let preview = result.text
                    .replacingOccurrences(of: "\n", with: " ")
                    .prefix(90)
                Toast.shared.show(
                    "Copied \(result.text.count) characters",
                    message: "“\(preview)\(result.text.count > 90 ? "…" : "")”",
                    symbol: "text.viewfinder",
                    duration: 3
                )
            }

            if let code = result.codes.first {
                offer(code, textWasCopied: !result.text.isEmpty)
            } else if result.text.isEmpty {
                Toast.shared.show("No text found", message: "Try selecting a larger or sharper area.", symbol: "text.viewfinder")
            }
        } catch {
            Toast.shared.show(
                "Couldn't capture the screen",
                message: error.localizedDescription,
                symbol: "exclamationmark.triangle.fill",
                duration: 4
            )
        }
    }

    private static func offer(_ code: String, textWasCopied: Bool) {
        let url = URL(string: code.trimmingCharacters(in: .whitespacesAndNewlines))
        let isLink = url?.scheme != nil && (url?.host != nil || url?.scheme == "mailto")

        var buttons = ["Copy", "Close"]
        if isLink { buttons.insert("Open", at: 0) }

        let choice = Alerts.show(
            "Code found in the selection",
            message: code + (textWasCopied ? "\n\nThe text was already copied; copying this replaces it." : ""),
            buttons: buttons,
            symbol: "qrcode"
        )

        switch buttons[safe: choice] {
        case "Open"?:
            if let url { NSWorkspace.shared.open(url) }
        case "Copy"?:
            copy(code)
            Toast.shared.show("Copied code contents", message: code, symbol: "qrcode")
        default:
            break
        }
    }

    private static func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
