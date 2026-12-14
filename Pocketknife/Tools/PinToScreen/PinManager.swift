import AppKit
import Observation
import PocketknifeKit

/// Pin to Screen: capture an area and keep it floating above every window.
@Observable
@MainActor
final class PinManager {
    static let shared = PinManager()

    private(set) var count = 0

    @ObservationIgnored private var panels: [PinPanel] = []
    @ObservationIgnored private var hasShownTip = false

    private init() {}

    func pinRegion() async {
        guard let selection = await RegionSelector.select() else { return }
        do {
            let image = try await ScreenCapture.capture(selection.rect, on: selection.screen)
            let panel = PinPanel(image: image, frame: selection.rect) { [weak self] closed in
                self?.remove(closed)
            }
            panels.append(panel)
            count = panels.count
            panel.orderFrontRegardless()
            panel.makeKey()

            if !hasShownTip {
                hasShownTip = true
                Toast.shared.show(
                    "Pinned",
                    message: "Drag to move · scroll or pinch to resize · right-click for options · double-click to close",
                    symbol: "pin.fill",
                    duration: 4
                )
            }
        } catch {
            Toast.shared.show("Couldn't capture the screen", message: error.localizedDescription, symbol: "exclamationmark.triangle.fill", duration: 4)
        }
    }

    func closeAll() {
        for panel in panels {
            panel.close()
        }
    }

    private func remove(_ panel: PinPanel) {
        panels.removeAll { $0 === panel }
        count = panels.count
    }
}
