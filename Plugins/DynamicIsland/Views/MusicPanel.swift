import AppKit
import SwiftUI

/// What's playing: a spinning record (or the cover) and, beside it, one block as tall as the record:
/// the song, its position, and the buttons centred under that.
struct MusicPanel: View {
    private var source: NowPlayingSource { .shared }
    private var options: NowPlayingOptions { IslandSettings.shared.config.nowPlaying }
    /// Where the pointer is dragging to, in seconds. The song only moves on release.
    @State private var target: Double?

    /// Too little room beside the record for the buttons: they go under it instead.
    private var isNarrow: Bool {
        let config = IslandSettings.shared.config
        return config.openWidth / max(1, config.textScale) < (options.skipButtons ? 440 : 380)
    }

    var body: some View {
        if let track = source.track {
            player(track)
        } else {
            IslandEmptyState(title: "Nothing is playing", detail: "Start something in any player and it shows up here.",
                             symbol: "music.note")
        }
    }

    @ViewBuilder
    private func player(_ track: NowPlayingTrack) -> some View {
        let tint = IslandTheme.legible(track.tint)
        if isNarrow {
            VStack(spacing: IslandTheme.spaceM) {
                HStack(spacing: IslandTheme.spaceL) {
                    picture(track, side: 72)
                    MusicWords(track: track, tint: tint)
                }
                MusicPosition(track: track, tint: tint, target: $target)
                MusicControls(track: track, tint: tint)
            }
            .padding(.vertical, IslandTheme.spaceXS)
        } else {
            HStack(spacing: 20) {
                picture(track, side: 128)
                VStack(spacing: 12) {
                    MusicWords(track: track, tint: tint)
                    MusicPosition(track: track, tint: tint, target: $target)
                    MusicControls(track: track, tint: tint)
                }
            }
            .padding(.vertical, IslandTheme.spaceXS)
        }
    }

    private func picture(_ track: NowPlayingTrack, side: CGFloat) -> some View {
        Group {
            if options.look == .disc { MusicRecord(track: track) } else { MusicCover(track: track) }
        }
        .frame(width: side, height: side)
        .background { glow(track.tint, side: side) }
    }

    /// The warmth around the record. It stays put and the island clips it.
    private func glow(_ tint: Color, side: CGFloat) -> some View {
        RadialGradient(colors: [tint.opacity(0.22), tint.opacity(0)], center: .center,
                       startRadius: 0, endRadius: side * 1.15)
            .frame(width: side * 2.3, height: side * 2.3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Picture

private struct MusicRecord: View {
    let track: NowPlayingTrack
    private var options: NowPlayingOptions { IslandSettings.shared.config.nowPlaying }

    var body: some View {
        DiscView(artwork: options.showArtwork ? track.artwork : nil,
                 appIcon: track.bundleID.map { AppIconCache.icon(for: $0) },
                 tint: track.tint, isPlaying: track.isPlaying, canSpin: !IslandTheme.reduceMotion)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .overlay { MusicPlayOverlay(isPlaying: track.isPlaying, shape: Circle()) }
    }
}

private struct MusicCover: View {
    let track: NowPlayingTrack
    private var options: NowPlayingOptions { IslandSettings.shared.config.nowPlaying }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Color.clear
            .overlay { picture }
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
                .scaledToFit()
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(track.tint.opacity(0.35))
        } else {
            Image(systemName: "music.note")
                .font(IslandTheme.icon(28))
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
                    .font(IslandTheme.icon(12))
                    .foregroundStyle(IslandTheme.ink)
                    .frame(width: 28, height: 28)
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

/// The time gone, the line, and the length. The times keep their width, so the line never jitters.
private struct MusicPosition: View {
    let track: NowPlayingTrack
    let tint: Color
    @Binding var target: Double?
    private var options: NowPlayingOptions { IslandSettings.shared.config.nowPlaying }

    var body: some View {
        // Live radio has no length, so there's no position to show.
        if track.duration > 0 {
            HStack(spacing: 10) {
                TimelineView(.animation(minimumInterval: 1, paused: !track.isPlaying || target != nil)) { context in
                    label(target ?? track.position(at: context.date), .leading)
                }
                if options.scrubber {
                    BarScrubber(track: track, tint: tint, target: $target)
                } else {
                    Spacer(minLength: 0)
                }
                label(track.duration, .trailing)
            }
        }
    }

    private func label(_ seconds: Double, _ alignment: Alignment) -> some View {
        // As wide as the length of the song, which is the longest it gets.
        Text(formatClock(track.duration)).hidden()
            .overlay(alignment: alignment) { Text(formatClock(seconds)).fixedSize() }
            .font(IslandTheme.font(.caption).monospacedDigit())
            .foregroundStyle(IslandTheme.inkSoft)
            .fixedSize()
            .accessibilityHidden(true)
    }
}

/// The line itself. Drag it to move through the song.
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
            .animation(target == nil ? IslandTheme.tick : nil, value: fraction)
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
    private var options: NowPlayingOptions { IslandSettings.shared.config.nowPlaying }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(track.title.isEmpty ? "Untitled" : track.title)
                .font(IslandTheme.font(.title))
                .foregroundStyle(IslandTheme.ink)
                .lineLimit(1)
                .help(track.title)
                .id(track.title)
                .transition(IslandTheme.swapTransition)
            if !(track.artist + track.album).isEmpty { artist }
            if options.lyrics { lyric }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(IslandTheme.swap, value: track.identity)
    }

    private var artist: some View {
        Text(track.artist.isEmpty ? track.album : track.artist)
            .font(IslandTheme.font(.detail))
            .foregroundStyle(IslandTheme.inkSoft)
            .lineLimit(1)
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

}

/// The buttons in the middle, with the player on one side and the sound output on the other. Both
/// sides are equally wide, so play sits exactly in the centre.
private struct MusicControls: View {
    let track: NowPlayingTrack
    let tint: Color
    private var source: NowPlayingSource { .shared }
    private var options: NowPlayingOptions { IslandSettings.shared.config.nowPlaying }

    var body: some View {
        HStack(spacing: 0) {
            player.frame(width: IslandTheme.button, height: IslandTheme.button)
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                if options.skipButtons {
                    IslandIconButton(symbol: "gobackward.15", size: 12, help: "Back 15 seconds", box: 28) { source.skip(by: -15) }
                }
                IslandIconButton(symbol: "backward.fill", size: 14, help: "Previous", box: 30) { source.previous() }
                IslandIconButton(symbol: track.isPlaying ? "pause.fill" : "play.fill", size: 15,
                                 help: track.isPlaying ? "Pause" : "Play", box: 38, tint: .black, fill: tint) { source.playPause() }
                IslandIconButton(symbol: "forward.fill", size: 14, help: "Next", box: 30) { source.next() }
                if options.skipButtons {
                    IslandIconButton(symbol: "goforward.15", size: 12, help: "Forward 15 seconds", box: 28) { source.skip(by: 15) }
                }
            }
            Spacer(minLength: 0)
            Group {
                if options.outputPicker { MusicOutputMenu() } else { Color.clear }
            }
            .frame(width: IslandTheme.button, height: IslandTheme.button)
        }
    }

    /// Where the music comes from. A click opens that app.
    @ViewBuilder
    private var player: some View {
        if let bundleID = track.bundleID,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let name = url.deletingPathExtension().lastPathComponent
            Button { NSWorkspace.shared.open(url) } label: {
                Image(nsImage: AppIconCache.icon(for: bundleID))
                    .resizable()
                    .frame(width: 20, height: 20)
                    .frame(width: IslandTheme.button, height: IslandTheme.button)
                    .contentShape(Rectangle())
            }
            .buttonStyle(IslandPressStyle())
            .help("Open \(name)")
            .accessibilityLabel("Open \(name)")
        } else {
            Color.clear
        }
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
            Image(systemName: "hifispeaker.fill")
                .font(IslandTheme.icon(13))
                .foregroundStyle(IslandTheme.ink)
                .frame(width: IslandTheme.button, height: IslandTheme.button)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(IslandPressStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(minWidth: IslandTheme.button, minHeight: IslandTheme.button)
        .help("Sound output")
        .accessibilityLabel("Sound output")
    }
}
