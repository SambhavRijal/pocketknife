import SwiftUI

@main
struct PocketknifeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.window)
    }
}

/// The menu bar icon. Lives in its own view so it re-renders when a toggle tool changes state.
private struct MenuBarLabel: View {
    private let state = AppState.shared

    private let recorder = ScreenRecorder.shared

    var body: some View {
        if recorder.isRecording {
            // Record symbol + elapsed time while a screen recording runs. One Text, because menu bar
            // labels reliably draw a single Image or Text (and in the template colour).
            Text("\(Image(systemName: "record.circle.fill")) \(recorder.elapsedText)")
                .monospacedDigit()
                .accessibilityLabel("Pocketknife, recording \(recorder.elapsedText)")
        } else {
            Image(state.menuBarImage)
                .renderingMode(.template)
                .accessibilityLabel("Pocketknife")
        }
    }
}
