import SwiftUI
import PocketknifeKit

@MainActor
final class CameraMirrorModule: PocketknifeModule {
    let id = "cameraMirror"
    let name = "Camera Mirror"
    let summary = "Quick mirrored camera preview before a call"
    let symbol = "person.crop.square"
    let color: Color = .purple

    var tools: [ToolDescriptor] {
        [ToolDescriptor(id: .cameraMirror, title: name, summary: summary, symbol: symbol,
                        group: .capture, tint: color, requiredPermissions: [.camera]) { source in
            CameraMirror.shared.toggle(anchor: source == .menu ? MenuBarPopover.lastFrame : nil)
        }]
    }

    func stop() {
        CameraMirror.shared.close()
    }
}
