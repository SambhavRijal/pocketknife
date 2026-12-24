import AppKit
import CoreMedia
import Observation
import SwiftUI
import PocketknifeKit

/// A click-through window covering one display. It shows the captured frame with the translations
/// inside it, in one commit, so text can never slide over the page. When there is nothing to
/// translate on this display it stays fully transparent.
@MainActor
final class TranslationOverlayWindow: NSPanel {
    struct Placement {
        let id: Int
        let image: CGImage
        /// In capture pixels, top-left origin.
        let rect: CGRect
        /// The rows that are really visible, e.g. when half of it is under a fixed header.
        let rows: Range<Int>
        let height: Int
    }

    private let root = CALayer()
    /// The picture of the page, only where a window with translations is to be seen.
    private let pages = CALayer(), texts = CALayer()
    private var layers: [Int: CALayer] = [:]
    private var shown: CMSampleBuffer?
    /// Front to back, in points from the top left of this display.
    var windows: [WindowMap.Window] = []
    /// Windows that had translations a moment ago, so nothing comes and goes with a single text.
    private var recent: [CGWindowID: Date] = [:]

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.layer = root
        view.wantsLayer = true
        root.frame = view.bounds
        root.masksToBounds = true
        for layer in [pages, texts] {
            layer.frame = root.bounds
            root.addSublayer(layer)
        }
        contentView = view
        setFrame(screen.frame, display: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ frame: CapturedFrame, _ placements: [Placement]) {
        let size = root.bounds.size
        let sx = size.width / CGFloat(frame.width), sy = size.height / CGFloat(frame.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let parts = placements.isEmpty ? [] : parts(for: placements.map { p in
            CGRect(x: p.rect.minX * sx, y: (p.rect.minY + CGFloat(p.rows.lowerBound)) * sy, width: p.rect.width * sx, height: CGFloat(p.rows.count) * sy)
        })
        while (pages.sublayers?.count ?? 0) < parts.count {
            let layer = CALayer()
            layer.contentsGravity = .resize
            pages.addSublayer(layer)
        }
        for (i, layer) in (pages.sublayers ?? []).enumerated() {
            guard i < parts.count else { layer.contents = nil; layer.isHidden = true; continue }
            let r = parts[i]
            layer.isHidden = false
            layer.contents = frame.surface
            layer.contentsRect = CGRect(x: r.minX / size.width, y: 1 - r.maxY / size.height, width: r.width / size.width, height: r.height / size.height)
            layer.frame = CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height)
        }
        shown = placements.isEmpty ? nil : frame.sample
        var unused = Set(layers.keys)
        for p in placements {
            unused.remove(p.id)
            let layer: CALayer
            if let existing = layers[p.id] {
                layer = existing
                // Drawn again, because the page behind it changed its colour.
                if (layer.contents as AnyObject?) !== p.image { layer.contents = p.image }
            } else {
                layer = CALayer()
                layer.contentsGravity = .resize
                layer.contents = p.image
                texts.addSublayer(layer)
                layers[p.id] = layer
            }
            let top = CGFloat(p.rows.lowerBound), count = CGFloat(p.rows.count), height = CGFloat(p.height)
            layer.contentsRect = CGRect(x: 0, y: 1 - (top + count) / height, width: 1, height: count / height)
            layer.frame = CGRect(x: p.rect.minX * sx, y: size.height - (p.rect.minY + top + count) * sy,
                                 width: p.rect.width * sx, height: count * sy)
        }
        for id in unused { layers.removeValue(forKey: id)?.removeFromSuperlayer() }
        CATransaction.commit()
    }

    /// Everything else on the screen, like the menu bar or a call in another window, stays as it
    /// is: no copy of it can be a moment behind, or a shade off.
    private func parts(for texts: [CGRect]) -> [CGRect] {
        let now = Date()
        recent = recent.filter { now.timeIntervalSince($0.value) < 2 }
        var loose = texts
        var result: [CGRect] = []
        var above: [CGRect] = []
        let screen = CGRect(origin: .zero, size: root.bounds.size)
        for window in windows {
            let own = window.rect.intersection(screen)
            guard !own.isNull, own.width > 1, own.height > 1 else { continue }
            let free = WindowMap.subtract(above, from: own)
            let inside = loose.filter { text in free.contains { $0.contains(CGPoint(x: text.midX, y: text.midY)) } }
            if !inside.isEmpty { recent[window.id] = now; loose.removeAll(where: inside.contains) }
            if recent[window.id] != nil { result += free }
            above.append(own)
        }
        return result + loose.map { $0.integral.intersection(screen) }.filter { !$0.isEmpty }
    }

    func setPeeking(_ peeking: Bool) {
        alphaValue = peeking ? 0 : 1
    }

    func dismiss() {
        orderOut(nil)
        pages.sublayers?.forEach { $0.contents = nil }
        shown = nil
    }
}

// MARK: - Control pill

/// A small floating bar at the top of the screen while the overlay is up: what's being
/// translated, Live state, and a close button. It fades out once the translation is showing.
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

    func setShown(_ shown: Bool) {
        ignoresMouseEvents = !shown
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            animator().alphaValue = shown ? 1 : 0
        }
    }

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
