import SwiftUI
import PocketknifeKit

@MainActor
final class LidAwakeModule: PocketknifeModule {
    let id = "lidClosedAwake"
    let name = "Lid-Closed Awake"
    let summary = "Keep running with the lid closed"
    let symbol = "laptopcomputer"
    let color: Color = .indigo

    var tools: [ToolDescriptor] {
        [ToolDescriptor(id: .lidClosedAwake, title: name, summary: summary, symbol: symbol,
                        activeSymbol: "laptopcomputer.and.arrow.down", group: .power, tint: color,
                        isToggle: true, dismissesMenu: false) { source in
            if source == .menu && !LidAwake.shared.isActive {
                MenuBarPopover.dismiss() // the confirmation alert shouldn't sit behind the popover
            }
            LidAwake.shared.toggle()
        }]
    }

    func start() {
        LidAwake.shared.checkOnLaunch()
    }

    func stop() {
        LidAwake.shared.prepareForQuit()
    }
}
