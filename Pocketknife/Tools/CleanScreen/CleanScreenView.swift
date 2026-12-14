import SwiftUI
import PocketknifeKit

/// Full-screen black/white surface for spotting dust and smudges.
/// Click to switch colors, hold for 2 seconds to exit. The keyboard stays locked.
struct CleanScreenView: View {
    private let session = CleaningSession.shared
    @State private var showHint = true

    var body: some View {
        let background = session.isWhite ? Color.white : Color.black

        ZStack(alignment: .bottom) {
            background

            if showHint {
                VStack(spacing: 6) {
                    Text("Click to switch black / white")
                    Text("Hold the click for 2 seconds to exit")
                }
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.gray)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            }

            Text(session.remainingText)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Color.gray.opacity(0.6))
                .padding(.bottom, 14)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .gesture(
            LongPressGesture(minimumDuration: 2)
                .onEnded { _ in session.finish() }
                .exclusively(before: TapGesture().onEnded {
                    session.isWhite.toggle()
                })
        )
        .task {
            try? await Task.sleep(for: .seconds(4))
            withAnimation(.easeOut(duration: 0.6)) { showHint = false }
        }
    }
}
