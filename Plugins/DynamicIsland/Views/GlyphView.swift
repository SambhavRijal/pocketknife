import AppKit
import QuartzCore
import SwiftUI

/// Draws one side of the compact island, at the menu bar's own text size.
struct GlyphView: View {
    let glyph: IslandGlyph
    var scale: CGFloat = 1
    /// Draws the short form, where the glyph has one.
    var isShort = false

    var body: some View {
        content
            .font(.system(size: 12 * scale, weight: .semibold, design: .rounded))
            .lineLimit(1)
    }

    @ViewBuilder
    private var content: some View {
        switch glyph {
        case .none:
            EmptyView()
        case .symbol(let name, let color):
            GlyphSymbol(name: name, color: color, size: 12 * scale)
        case .text(let string, let color):
            Text(string)
                .monospacedDigit()
                .foregroundStyle(color)
                .truncationMode(.tail)
                // A little smaller beats cutting off the last letter.
                .minimumScaleFactor(0.85)
                .contentTransition(IslandTheme.reduceMotion ? .opacity : .numericText())
        case .image(let image):
            picture(image)
        case .appIcon(let identifier):
            Image(nsImage: AppIconCache.icon(for: identifier))
                .resizable()
                .frame(width: 16 * scale, height: 16 * scale)
        case .waveform(let color, let playing):
            WaveformView(color: NSColor(IslandTheme.legible(color)), isPlaying: playing)
                .frame(width: 16 * scale, height: 11 * scale)
        case .ring(let fraction, let color):
            ring(fraction, color)
        case .bar(let fraction, let color):
            bar(fraction, color)
        case .battery(let fraction, let charging):
            battery(fraction, charging)
        case .countdown(let date, let color) where isShort:
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(Self.shortTime(date.timeIntervalSince(context.date)))
                    .monospacedDigit()
                    .foregroundStyle(color)
                    .minimumScaleFactor(0.8)
            }
        case .countdown(let date, let color):
            Text(timerInterval: Date()...max(date, Date()), countsDown: true)
                .monospacedDigit()
                .foregroundStyle(color)
                .minimumScaleFactor(0.85)
        case .stopwatch(let date, let color) where isShort:
            TimelineView(.periodic(from: date, by: 1)) { context in
                Text(Self.shortTime(context.date.timeIntervalSince(date), roundedUp: false))
                    .monospacedDigit()
                    .foregroundStyle(color)
                    .minimumScaleFactor(0.8)
            }
        case .stopwatch(let date, let color):
            Text(date, style: .timer)
                .monospacedDigit()
                .foregroundStyle(color)
                .minimumScaleFactor(0.85)
        case .dot(let color):
            Circle().fill(color).frame(width: 7 * scale, height: 7 * scale)
        }
    }

    /// Artwork is round like the record it opens into; with the cover look, and for every other
    /// picture, it's a rounded square.
    private func picture(_ image: NSImage) -> some View {
        // Leaves an even margin above and below at menu bar height.
        let side = 16 * scale
        let isRecord = IslandSettings.shared.config.nowPlaying.look == .disc
            && NowPlayingSource.shared.shownCover === image
        return Image(nsImage: image)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: isRecord ? side / 2 : 5 * scale,
                                        style: isRecord ? .circular : .continuous))
    }

    private func ring(_ fraction: Double, _ color: Color) -> some View {
        ZStack {
            Circle().stroke(IslandTheme.track, lineWidth: 2.5 * scale)
            Circle().trim(from: 0, to: CGFloat(max(0.02, min(1, fraction))))
                .stroke(color, style: StrokeStyle(lineWidth: 2.5 * scale, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(IslandTheme.shift, value: fraction)
        }
        .frame(width: 13 * scale, height: 13 * scale)
    }

    private func bar(_ fraction: Double, _ color: Color) -> some View {
        let width = (isShort ? 28 : 56) * scale
        return ZStack(alignment: .leading) {
            Capsule().fill(IslandTheme.track)
            Capsule().fill(color).frame(width: width * CGFloat(max(0, min(1, fraction))))
        }
        .frame(width: width, height: 5 * scale)
        .animation(IslandTheme.hover, value: fraction)
    }

    private func battery(_ fraction: Double, _ charging: Bool) -> some View {
        let color = charging ? IslandTheme.live : (fraction <= 0.2 ? IslandTheme.danger : IslandTheme.ink)
        return HStack(spacing: 4) {
            Text("\(Int((fraction * 100).rounded()))%")
                .monospacedDigit()
                .minimumScaleFactor(0.85)
            if !isShort { Image(systemName: Self.batterySymbol(fraction, charging)) }
        }
        .foregroundStyle(color)
    }

    /// "45s", "25m", "1h40", "12h".
    static func shortTime(_ seconds: Double, roundedUp: Bool = true) -> String {
        let left = max(0, Int(seconds.rounded(roundedUp ? .up : .down)))
        if left < 60 { return "\(left)s" }
        let minutes = (left + (roundedUp ? 59 : 0)) / 60
        if minutes < 100 { return "\(minutes)m" }
        return minutes < 600 ? "\(minutes / 60)h\(String(format: "%02d", minutes % 60))" : "\(minutes / 60)h"
    }

    static func batterySymbol(_ fraction: Double, _ charging: Bool) -> String {
        if charging { return "battery.100percent.bolt" }
        switch fraction {
        case ..<0.13: return "battery.0percent"
        case ..<0.38: return "battery.25percent"
        case ..<0.63: return "battery.50percent"
        case ..<0.88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

/// A symbol that bounces when it changes. A question's raised hand bounces twice when it arrives,
/// then holds still: it waits, it doesn't nag.
private struct GlyphSymbol: View {
    let name: String
    let color: Color
    let size: CGFloat
    @State private var arrivals = 0

    var body: some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(color)
            .contentTransition(.symbolEffect(.replace))
            .symbolEffect(.bounce, value: IslandTheme.reduceMotion ? "" : name)
            .symbolEffect(.bounce, options: .repeat(2), value: arrivals)
            .onAppear {
                if name.hasPrefix("hand.raised"), !IslandTheme.reduceMotion { arrivals += 1 }
            }
    }
}

/// App icons by bundle id or .app path, looked up once.
@MainActor
enum AppIconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for identifier: String) -> NSImage {
        if let cached = cache[identifier] { return cached }
        let workspace = NSWorkspace.shared
        let icon: NSImage
        if identifier.hasPrefix("/") {
            icon = workspace.icon(forFile: identifier)
        } else if let url = workspace.urlForApplication(withBundleIdentifier: identifier) {
            icon = workspace.icon(forFile: url.path)
        } else {
            icon = NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil) ?? NSImage()
        }
        cache[identifier] = icon
        return icon
    }
}

/// Music bars animated by Core Animation, so the movement runs in the window server and costs
/// the app nothing per frame. Stops completely while paused.
struct WaveformView: NSViewRepresentable {
    var color: NSColor
    var isPlaying: Bool

    func makeNSView(context: Context) -> WaveformNSView { WaveformNSView() }

    func updateNSView(_ view: WaveformNSView, context: Context) {
        view.update(color: color, playing: isPlaying)
    }
}

final class WaveformNSView: NSView {
    private var bars: [CALayer] = []
    private var playing = false
    /// Real-sound mode: bar heights come from `AudioLevels` instead of a loop.
    private var meterTimer: Timer?
    private var listening = false
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for _ in 0..<4 {
            let bar = CALayer()
            bar.cornerRadius = 1.25
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            layer?.addSublayer(bar)
            bars.append(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let width: CGFloat = 2.5, gap = (bounds.width - width * 4) / 3
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
            bar.position = CGPoint(x: CGFloat(index) * (width + gap) + width / 2, y: bounds.midY)
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopListening() } else if playing { update(color: currentColor, playing: true, force: true) }
    }

    private var currentColor: NSColor = .white

    private var wantsRealSound: Bool {
        MainActor.assumeIsolated { IslandSettings.shared.config.musicReactiveBars }
    }

    private func startListening() {
        guard !listening else { return }
        listening = true
        MainActor.assumeIsolated { AudioLevels.shared.retain() }
        for bar in bars { bar.removeAllAnimations() }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyLevels() }
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }

    private func stopListening() {
        guard listening else { return }
        listening = false
        meterTimer?.invalidate()
        meterTimer = nil
        MainActor.assumeIsolated { AudioLevels.shared.release() }
    }

    private func applyLevels() {
        let levels = AudioLevels.shared.levels
        CATransaction.begin()
        CATransaction.setAnimationDuration(1.0 / 30)
        for (index, bar) in bars.enumerated() {
            let level = CGFloat(index < levels.count ? levels[index] : 0)
            bar.transform = CATransform3DMakeScale(1, 0.22 + 0.78 * level, 1)
        }
        CATransaction.commit()
    }

    func update(color: NSColor, playing: Bool, force: Bool = false) {
        currentColor = color
        for bar in bars { bar.backgroundColor = color.cgColor }
        if playing, window != nil, wantsRealSound, !reduceMotion {
            self.playing = true
            startListening()
            return
        }
        let wasListening = listening
        stopListening()
        guard force || wasListening || playing != self.playing || bars.first?.animationKeys() == nil else { return }
        self.playing = playing
        let durations: [Double] = [0.42, 0.55, 0.37, 0.48]
        let lows: [CGFloat] = [0.3, 0.45, 0.25, 0.4]
        for (index, bar) in bars.enumerated() {
            bar.removeAllAnimations()
            if playing, !reduceMotion {
                let animation = CABasicAnimation(keyPath: "transform.scale.y")
                animation.fromValue = lows[index]
                animation.toValue = 1.0
                animation.duration = durations[index]
                animation.autoreverses = true
                animation.repeatCount = .infinity
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bar.add(animation, forKey: "wave")
            } else {
                bar.transform = CATransform3DMakeScale(1, playing ? 0.8 : 0.3, 1)
            }
        }
    }
}
