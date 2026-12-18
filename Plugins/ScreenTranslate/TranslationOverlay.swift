import AppKit
import Observation
import SwiftUI
import PocketknifeKit

/// A translated block, ready to draw.
struct TranslatedBlock: Identifiable {
    let id: String
    let rect: CGRect
    let text: String
    let fontSize: CGFloat
    let lineCount: Int
    let background: Color
    let foreground: Color

    init(block: ScreenTextBlock, translation: String, matchColors: Bool) {
        // Stable across Live passes, so unchanged text doesn't flicker.
        id = "\(Int(block.rect.minX / 4))-\(Int(block.rect.minY / 4))-\(block.text.hashValue)"
        rect = block.rect
        text = translation
        fontSize = max(8, block.lineHeight * 0.8)
        lineCount = block.lineCount
        if matchColors {
            background = Color(nsColor: block.background)
            foreground = Color(nsColor: block.foreground)
        } else {
            background = Color.black.opacity(0.82)
            foreground = .white
        }
    }
}

@Observable
@MainActor
final class OverlayModel {
    var blocks: [TranslatedBlock] = []
    var peeking = false
}

/// A click-through window covering one display, drawing translations over the original text.
/// It sits above full-screen apps and videos, and ScreenReader leaves it out of its captures.
@MainActor
final class TranslationOverlayWindow: NSPanel {
    private let model = OverlayModel()

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let hosting = NSHostingView(rootView: OverlayView(model: model))
        hosting.frame = NSRect(origin: .zero, size: screen.frame.size)
        contentView = hosting
        setFrame(screen.frame, display: false)
        alphaValue = 0
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ blocks: [TranslatedBlock]) {
        withAnimation(.easeOut(duration: 0.15)) {
            model.blocks = blocks
        }
        if !isVisible || alphaValue < 1 {
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                animator().alphaValue = 1
            }
        }
    }

    func setPeeking(_ peeking: Bool) {
        withAnimation(.easeInOut(duration: 0.12)) {
            model.peeking = peeking
        }
    }

    func fadeOut() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in self?.orderOut(nil) }
        }
    }
}

private struct OverlayView: View {
    let model: OverlayModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(model.blocks) { block in
                BlockView(block: block)
            }
        }
        .opacity(model.peeking ? 0 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
    }
}

private struct BlockView: View {
    let block: TranslatedBlock

    var body: some View {
        // Cover the original glyphs fully, including descenders and anti-aliasing.
        let padX = max(2, block.fontSize * 0.18)
        let padY = max(1, block.fontSize * 0.12)
        let frame = block.rect.insetBy(dx: -padX, dy: -padY)

        Text(block.text)
            .font(.system(size: block.fontSize, weight: .medium))
            .foregroundStyle(block.foreground)
            .lineLimit(block.lineCount == 1 ? 1 : nil)
            .minimumScaleFactor(0.4)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, padX * 0.5)
            .frame(width: frame.width, height: frame.height, alignment: block.lineCount == 1 ? .leading : .topLeading)
            .background(RoundedRectangle(cornerRadius: min(4, frame.height * 0.2), style: .continuous).fill(block.background))
            .position(x: frame.midX, y: frame.midY)
            .transition(.opacity)
    }
}

// MARK: - Control pill

/// A small floating bar at the top of the screen while the overlay is up: what's being
/// translated, Live state, and a close button. It's the only part that takes clicks.
@MainActor
final class TranslationControlPill: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false

        let hosting = NSHostingView(rootView: PillView().pkAccent())
        contentView = hosting
        place(size: NSSize(width: 420, height: 40))
        orderFrontRegardless()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func place(size: NSSize) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 10,
                        width: size.width, height: size.height), display: true)
    }
}

private struct PillView: View {
    private let translator = ScreenTranslator.shared
    private let settings = ScreenTranslateSettings.shared

    var body: some View {
        HStack(spacing: 10) {
            if translator.isWorking && translator.translatedCount == 0 {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "translate")
                    .foregroundStyle(.teal)
            }
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            if translator.isLive {
                HStack(spacing: 4) {
                    Circle().fill(.red).frame(width: 6, height: 6)
                        .opacity(translator.isWorking ? 1 : 0.5)
                    Text("Live").font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(.red.opacity(0.15)))
            }
            Spacer(minLength: 4)
            Text("Hold ⌥ for original")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Button {
                translator.dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Show the original")
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
    }

    private var title: String {
        let target = ScreenTranslateSettings.name(of: settings.targetLanguage)
        if translator.translatedCount == 0 {
            return translator.isWorking ? "Reading the screen…" : "Watching for text to translate"
        }
        let sources = translator.sourceNames.prefix(2).joined(separator: ", ")
        return sources.isEmpty ? "Translated into \(target)" : "\(sources) → \(target)"
    }
}
