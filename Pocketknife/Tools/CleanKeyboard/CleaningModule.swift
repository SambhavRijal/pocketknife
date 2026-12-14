import SwiftUI
import PocketknifeKit

/// Clean Keyboard and Clean Screen: both lock the keyboard for the cleaning timer.
@MainActor
final class CleaningModule: PocketknifeModule {
    let id = "cleaning"
    let name = "Clean Keyboard & Screen"
    let summary = "Lock the keyboard, or black out the screen, while you wipe"
    let symbol = "sparkles"
    let color: Color = .mint

    var tools: [ToolDescriptor] {
        [
            ToolDescriptor(id: .cleanKeyboard, title: "Clean Keyboard",
                           summary: "Lock the keyboard while you wipe it", symbol: "keyboard",
                           group: .clean, tint: .mint, requiredPermissions: [.accessibility]) { _ in
                CleaningSession.shared.start(.keyboard)
            },
            ToolDescriptor(id: .cleanScreen, title: "Clean Screen",
                           summary: "Black/white full screen to spot dust and smudges", symbol: "display",
                           group: .clean, tint: .teal, requiredPermissions: [.accessibility]) { _ in
                CleaningSession.shared.start(.screen)
            },
        ]
    }

    /// Never quit with the keyboard still locked.
    func stop() {
        if CleaningSession.shared.isActive {
            CleaningSession.shared.finish()
        }
    }
}
