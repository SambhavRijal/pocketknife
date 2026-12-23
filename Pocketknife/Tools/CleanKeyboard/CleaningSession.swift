import AppKit
import Observation
import SwiftUI
import PocketknifeKit

/// Runs a Clean Keyboard or Clean Screen session: locks the keyboard, covers every
/// display, counts down, and always unlocks when the timer ends.
@Observable
@MainActor
final class CleaningSession {
    static let shared = CleaningSession()

    enum Kind {
        case keyboard
        case screen
    }

    private(set) var kind: Kind?
    private(set) var totalSeconds = 60
    private(set) var endDate = Date()
    private(set) var now = Date()
    /// Clean Screen: white shows smudges, black shows dust.
    var isWhite = false

    @ObservationIgnored private var windows: [NSWindow] = []
    @ObservationIgnored private var tickTask: Task<Void, Never>?

    private init() {}

    var isActive: Bool { kind != nil }

    var remainingSeconds: Int {
        max(0, Int(endDate.timeIntervalSince(now).rounded(.up)))
    }

    var remainingText: String {
        String(format: "%d:%02d", remainingSeconds / 60, remainingSeconds % 60)
    }

    var progress: Double {
        totalSeconds > 0 ? Double(remainingSeconds) / Double(totalSeconds) : 0
    }

    func start(_ kind: Kind) {
        guard self.kind == nil else { return }

        guard KeyboardLock.shared.lock() else {
            Toast.shared.show(
                "Couldn't lock the keyboard",
                message: "Turn on Pocketknife in System Settings ▸ Privacy & Security ▸ Accessibility, then relaunch it.",
                symbol: "exclamationmark.triangle.fill",
                duration: 4
            )
            return
        }

        totalSeconds = ToolSettings.shared.cleaningSeconds
        now = Date()
        endDate = now.addingTimeInterval(TimeInterval(totalSeconds))
        isWhite = false
        self.kind = kind

        NSApp.activate()
        let mouse = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            let window = OverlayWindow(screen: screen)
            let root: AnyView = kind == .keyboard ? AnyView(CleanKeyboardOverlay()) : AnyView(CleanScreenView())
            window.contentView = FirstMouseHostingView(rootView: root)
            window.orderFrontRegardless()
            if screen.frame.contains(mouse) {
                window.makeKey()
            }
            windows.append(window)
        }
        if kind == .screen {
            NSCursor.hide()
        }

        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                self.now = Date()
                if self.remainingSeconds <= 0 {
                    self.finish()
                    return
                }
            }
        }
    }

    func finish() {
        guard let kind else { return }
        tickTask?.cancel()
        tickTask = nil
        KeyboardLock.shared.unlock()
        if kind == .screen {
            NSCursor.unhide()
        }
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        self.kind = nil
        Toast.shared.show(
            "Keyboard unlocked",
            message: kind == .screen ? "Screen cleaning finished." : "Keyboard cleaning finished.",
            symbol: "keyboard"
        )
    }
}

/// "Keyboard locked — clean away" overlay.
struct CleanKeyboardOverlay: View {
    private let session = CleaningSession.shared

    var body: some View {
        ZStack {
            Color.black.opacity(0.72)

            VStack(spacing: 14) {
                Image(systemName: "keyboard")
                    .font(.system(size: 30))
                    .frame(width: 56, height: 56)
                    .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                Text("Keyboard locked — clean away")
                    .font(.system(size: 20, weight: .semibold))

                Text(session.remainingText)
                    .font(.system(size: 56, weight: .semibold))
                    .monospacedDigit()

                ProgressView(value: session.progress)
                    .progressViewStyle(.linear)
                    .tint(Appearance.shared.accentColor)

                Button {
                    session.finish()
                } label: {
                    Text("Unlock")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.white, in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(PKPressStyle())

                Text("Click Unlock with your trackpad or mouse. Keys unlock automatically when the timer ends.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.white)
            .padding(28)
            .frame(width: 380)
            .pkSurface(cornerRadius: 26, floating: true)
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .pkAccent()
    }
}
