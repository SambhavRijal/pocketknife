import AppKit
import SwiftUI
import PocketknifeKit

@MainActor
final class ScreenRecordingModule: PocketknifeModule {
    let id = "screenRecording"
    let name = "Screen recording"
    let summary = "Screen, window or area, with audio"
    let symbol = "record.circle.fill"
    let color: Color = .red

    var utilities: [UtilityItem] {
        [UtilityItem(id: "screenRecording", title: name, subtitle: summary, symbol: symbol,
                     color: color, order: 20) {
            ScreenRecordingPanel()
        }]
    }

    func start() {
        ScreenRecorder.shared.setUp()
    }

    /// Lets a running recording finish saving before the app quits.
    func shouldTerminate() -> NSApplication.TerminateReply {
        ScreenRecorder.shared.handleTermination()
    }
}
