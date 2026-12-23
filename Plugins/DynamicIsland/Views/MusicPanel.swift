import AppKit
import SwiftUI

/// What's playing: a spinning record (or the cover), with the song and the controls beside it.
struct MusicPanel: View {
    private var source: NowPlayingSource { .shared }
    private var options: NowPlayingOptions { IslandSettings.shared.config.nowPlaying }
    /// Where the pointer is dragging to, in seconds. The song only moves on release.
    @State private var target: Double?

    static let discSize: CGFloat = 132

    var body: some View {
        if let track = source.track {
            player(track)
        } else {
            IslandEmptyState(title: "Nothing is playing", detail: "Start something in any player and it shows up here.",
                             symbol: "music.note")
        }
    }

    private func player(_ track: NowPlayingTrack) -> some View {
        let tint = IslandTheme.legible(track.tint)
        return HStack(alignment: .top, spacing: 20) {
            Group {
                if options.look == .disc {
                    MusicRecord(track: track, tint: tint, target: $target)
                } else {
                    MusicCover(track: track)
                }
            }
            .frame(width: Self.discSize, height: Self.discSize)
            MusicWords(track: track, tint: tint, target: $target)
                .frame(minHeight: Self.discSize, alignment: .top)
        }
        .background(alignment: .topLeading) { glow(track.tint) }
    }

    /// The warmth around the record. It stays put and the island clips it.
    private func glow(_ tint: Color) -> some View {
        RadialGradient(colors: [tint.opacity(0.22), tint.opacity(0)], center: .center, startRadius: 0, endRadius: 150)
            .frame(width: 300, height: 300)
            .offset(x: (Self.discSize - 300) / 2, y: (Self.discSize - 300) / 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Picture

private struct MusicRecord: View {
    let track: NowPlayingTrack
    let tint: Color
    @Binding var target: Double?
    private var options: NowPlayingOptions { IslandSettings.shared.config.nowPlaying }

    var body: some View {
        ZStack {
            DiscView(artwork: options.showArtwork ? track.artwork : nil,
                     appIcon: track.bundleID.map { AppIconCache.icon(for: $0) },
                     tint: track.tint, isPlaying: track.isPlaying, canSpin: !IslandTheme.reduceMotion)
                .frame(width: 112, height: 112)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            MusicPlayOverlay(isPlaying: track.isPlaying, shape: Circle())
                .frame(width: 104, height: 104)
            if options.scrubber, track.duration > 0 {
                RingScrubber(track: track, tint: tint, target: $target)
            }
        }
    }
}

private struct MusicCover: View {
    let track: NowPlayingTrack
    private var options: NowPlayingOptions { IslandSettings.shared.config.nowPlaying }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        picture
            .frame(width: MusicPanel.discSize, height: MusicPanel.discSize)
            .clipShape(shape)
            .accessibilityHidden(true)
            .overlay { MusicPlayOverlay(isPlaying: track.isPlaying, shape: shape) }
    }

    @ViewBuilder
    private var picture: some View {
        if options.showArtwork, let image = track.artwork {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
        } else if let bundleID = track.bundleID {
            Image(nsImage: AppIconCache.icon(for: bundleID))
                .resizable()
                .frame(width: 64, height: 64)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(track.tint.opacity(0.35))
        } else {
            Image(systemName: "music.note")
                .font(IslandTheme.icon(36))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(IslandTheme.surface)
        }
    }
}

/// Clicking the record or the cover plays and pauses; the badge says so on hover. VoiceOver uses
/// the button beside it instead.
private struct MusicPlayOverlay<S: Shape>: View {
    let isPlaying: Bool
    let shape: S
    @State private var hovering = false

    var body: some View {
        Button { NowPlayingSource.shared.playPause() } label: {
            ZStack {
                Color.clear
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(IslandTheme.icon(14))
                    .foregroundStyle(IslandTheme.ink)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.black.opacity(0.72)))
                    .opacity(hovering ? 1 : 0)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(IslandTheme.hover, value: hovering)
        .accessibilityHidden(true)
    }
}

// MARK: - Position

/// The band around the record that takes the pointer: not the record itself, so a click on it
/// still plays and pauses.
private struct RingBand: Shape {
    func path(in rect: CGRect) -> Path {
        let middle = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        for radius in [54, 74] as [CGFloat] {
            path.addEllipse(in: CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2))
        }
        return path
    }
}

/// The song's position as a ring around the record. Drag it to move through the song.
private struct RingScrubber: View {
    let track: NowPlayingTrack
    let tint: Color
    @Binding var target: Double?
    @State private var hovering = false

    private var line: CGFloat { hovering || target != nil ? 6 : 4 }

    var body: some View {
        // One update a second; Core Animation fills in the movement between them.
        TimelineView(.animation(minimumInterval: 1, paused: !track.isPlaying || target != nil)) { context in
            let position = target ?? track.position(at: context.date)
            ring(min(1, max(0, position / track.duration)))
                .modifier(MusicPositionAccessibility(track: track, position: position))
        }
        .frame(width: 148, height: 148)
        .contentShape(RingBand(), eoFill: true)
        .onHover { hovering = $0 }
        .gesture(drag)
        .animation(IslandTheme.hover, value: line)
    }

    private func ring(_ fraction: Double) -> some View {
        ZStack {
            Circle().stroke(IslandTheme.track, lineWidth: line)
            Circle().trim(from: 0, to: fraction)
                .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle().fill(IslandTheme.ink)
                .frame(width: 12, height: 12)
                .offset(y: -64)
                .rotationEffect(.degrees(360 * fraction))
                .opacity(hovering || target != nil ? 1 : 0)
        }
        .frame(width: 128, height: 128)
        .animation(target == nil && !IslandTheme.reduceMotion ? Animation.linear(duration: 1) : nil, value: fraction)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let dx = value.location.x - 74, dy = value.location.y - 74
                var fraction = Double(atan2(dx, -dy)) / (2 * Double.pi)
                if fraction < 0 { fraction += 1 }
                if let target {
                    // Stop at both ends: crossing the top never jumps from the end to the start.
                    let last = target / track.duration
                    if abs(fraction - last) > 0.5 { fraction = last > 0.5 ? 1 : 0 }
                }
                target = fraction * track.duration
            }
            .onEnded { _ in
                if let target { NowPlayingSource.shared.seek(to: target) }
                target = nil
            }
    }
}

/// The same position as a straight bar, for the cover look.
private struct BarScrubber: View {
    let track: NowPlayingTrack
    let tint: Color
    @Binding var target: Double?
    @State private var hovering = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: !track.isPlaying || target != nil)) { context in
            let position = target ?? track.position(at: context.date)
            bar(min(1, max(0, position / track.duration)))
                .modifier(MusicPositionAccessibility(track: track, position: position))
        }
        .frame(height: 16)
        .onHover { hovering = $0 }
        .animation(IslandTheme.hover, value: hovering)
    }

    private func bar(_ fraction: Double) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(IslandTheme.track)
                Capsule().fill(tint).frame(width: proxy.size.width * CGFloat(fraction))
            }
            .frame(height: hovering || target != nil ? 6 : 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(drag(width: proxy.size.width))
            .animation(target == nil && !IslandTheme.reduceMotion ? Animation.linear(duration: 1) : nil, value: fraction)
        }
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                target = Double(min(1, max(0, value.location.x / max(width, 1)))) * track.duration
            }
            .onEnded { _ in
                if let target { NowPlayingSource.shared.seek(to: target) }
                target = nil
            }
    }
}

private struct MusicPositionAccessibility: ViewModifier {
    let track: NowPlayingTrack
    let position: Double

    func body(content: Content) -> some View {
        content
            .accessibilityElement()
            .accessibilityLabel("Position")
            .accessibilityValue("\(Self.spoken(position)) of \(Self.spoken(track.duration))")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: NowPlayingSource.shared.skip(by: 15)
                case .decrement: NowPlayingSource.shared.skip(by: -15)
                @unknown default: break
                }
            }
    }

    /// "1 minute 24"
    private static func spoken(_ seconds: Double) -> String {
        let total = seconds.isFinite ? Int(max(0, seconds)) : 0
        let minutes = total / 60, rest = total % 60
        if minutes == 0 { return "\(rest) seconds" }
        return "\(minutes) minute\(minutes == 1 ? "" : "s") \(rest)"
    }
}

// MARK: - Words and buttons

private struct MusicWords: View {
    let track: NowPlayingTrack
    let tint: Color
    @Binding var target: Double?
    private var source: NowPlayingSource { .shared }
    private var options: NowPlayingOptions { IslandSettings.shared.config.nowPlaying }

    var body: some View {
        VStack(alignment: .leading, spacing: IslandTheme.spaceXS) {
            Text(track.title.isEmpty ? "Untitled" : track.title)
                .font(IslandTheme.font(.title))
                .foregroundStyle(IslandTheme.ink)
                .lineLimit(1)
                .help(track.title)
            artist
            if options.lyrics { lyric }
            Spacer(minLength: 0)
            if options.look == .cover, options.scrubber, track.duration > 0 {
                BarScrubber(track: track, tint: tint, target: $target)
            }
            controls
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The artist, with the player's icon so you can tell where the music comes from.
    private var artist: some View {
        HStack(spacing: 6) {
            if options.showArtwork, track.artwork != nil, let bundleID = track.bundleID {
                Image(nsImage: AppIconCache.icon(for: bundleID))
                    .resizable()
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
            }
            Text(track.artist.isEmpty ? track.album : track.artist)
                .font(IslandTheme.font(.detail))
                .foregroundStyle(IslandTheme.inkSoft)
                .lineLimit(1)
        }
        .help([track.artist, track.album].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    /// Its line is kept free while lyrics are on, so nothing jumps between two lines.
    private var lyric: some View {
        TimelineView(.animation(minimumInterval: 0.5, paused: !track.isPlaying)) { context in
            let line = LyricsSource.shared.line(at: track.position(at: context.date)) ?? ""
            Text(line)
                .font(IslandTheme.font(.body))
                .foregroundStyle(tint)
                .lineLimit(1)
                .id(line)
                .transition(.opacity)
                .animation(IslandTheme.swap, value: line)
        }
        .frame(height: max(20, IslandTheme.lineHeight(.body)), alignment: .leading)
    }

    private var controls: some View {
        HStack(spacing: 6) {
            if options.skipButtons {
                IslandIconButton(symbol: "gobackward.15", size: 15, help: "Back 15 seconds", box: 34) { source.skip(by: -15) }
            }
            IslandIconButton(symbol: "backward.fill", size: 17, help: "Previous", box: 34) { source.previous() }
            IslandIconButton(symbol: track.isPlaying ? "pause.fill" : "play.fill", size: 19,
                             help: track.isPlaying ? "Pause" : "Play", box: 44, tint: .black, fill: tint) { source.playPause() }
            IslandIconButton(symbol: "forward.fill", size: 17, help: "Next", box: 34) { source.next() }
            if options.skipButtons {
                IslandIconButton(symbol: "goforward.15", size: 15, help: "Forward 15 seconds", box: 34) { source.skip(by: 15) }
            }
            Spacer(minLength: 0)
            if !options.skipButtons { time }
            if options.outputPicker { MusicOutputMenu() }
        }
    }

    private var time: some View {
        TimelineView(.animation(minimumInterval: 1, paused: !track.isPlaying || target != nil)) { context in
            let position = target ?? track.position(at: context.date)
            Text(track.duration > 0 ? "\(formatClock(position)) of \(formatClock(track.duration))" : formatClock(position))
                .font(IslandTheme.font(.caption).monospacedDigit())
                .foregroundStyle(IslandTheme.inkFaint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .accessibilityHidden(true)
    }
}

/// Picks where the sound goes.
private struct MusicOutputMenu: View {
    var body: some View {
        Menu {
            ForEach(AudioHUDSource.outputDevices(), id: \.id) { device in
                Button {
                    AudioHUDSource.setDefaultOutput(device.id)
                } label: {
                    if device.isDefault {
                        Label(device.name, systemImage: "checkmark")
                    } else {
                        Text(device.name)
                    }
                }
            }
        } label: {
            Image(systemName: "airplayaudio")
                .font(IslandTheme.icon(14))
                .foregroundStyle(IslandTheme.inkSoft)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(minWidth: 30, minHeight: 30)
        .help("Sound output")
        .accessibilityLabel("Sound output")
    }
}
