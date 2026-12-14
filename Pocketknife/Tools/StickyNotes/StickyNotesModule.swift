import SwiftUI
import PocketknifeKit

@MainActor
final class StickyNotesModule: PocketknifeModule {
    let id = "stickyNotes"
    let name = "Sticky Notes"
    let summary = "Notes that float on your desktop"
    let symbol = "note.text.badge.plus"
    let color: Color = .yellow

    var quickPanelItems: [QuickPanelItem] {
        [QuickPanelItem(id: "stickyNote", title: "New Note", symbol: symbol, color: color) {
            _ = StickyNotes.shared.newNote()
        }]
    }

    func start() {
        StickyNotes.shared.restore()
    }

    func stop() {
        StickyNotes.shared.save()
    }
}
