import AppKit
import SwiftUI

/// "Try It" in Settings: shows what each activity looks like without waiting for a real event.
@MainActor
enum IslandSamples {
    static func show(_ kind: ActivityKind) {
        let center = IslandCenter.shared
        func sample(_ leading: IslandGlyph, _ trailing: IslandGlyph, _ title: String, _ subtitle: String? = nil) {
            center.show(IslandActivity(id: "sample:\(kind.rawValue)", kind: kind, leading: leading, trailing: trailing,
                                       title: title, subtitle: subtitle, isTransient: true), seconds: 3.5, evenIfOff: true)
        }
        switch kind {
        case .nowPlaying:
            if NowPlayingSource.shared.track != nil {
                center.expand(panel: .nowPlaying)
            } else {
                sample(.symbol("music.note", .pink), .waveform(.pink, true), "Sample song", "Sample artist")
            }
        case .volumeHUD:
            let device = AudioHUDSource.defaultOutput()
            AudioHUDSource.shared.showHUD(level: Double(AudioHUDSource.volume(device)), muted: AudioHUDSource.isMuted(device))
        case .brightnessHUD:
            sample(.symbol("sun.max.fill", .white), .bar(0.65, .white), "Brightness 65%")
        case .charging:
            let fraction = PowerSource.shared.state?.fraction ?? PowerSource.read()?.fraction ?? 0.72
            sample(.symbol("bolt.fill", .green), .battery(fraction, true), "Charging", "full in 1 h 10 min")
        case .lowBattery:
            sample(.symbol("battery.25percent", .red), .battery(0.12, false), "Low Battery", "About 25 min left")
        case .bluetooth:
            sample(.symbol("airpodspro", .white), .ring(0.84, .green), "AirPods Pro", "Left 84%, right 86%, case 60%")
        case .timer:
            TimerSource.shared.startCountdown(minutes: 10.0 / 60, label: "Sample timer")
        case .microphone:
            sample(.dot(.orange), .symbol("mic.fill", .orange), "Microphone in use")
        case .camera:
            sample(.dot(.green), .symbol("video.fill", .green), "Camera in use")
        case .calendar:
            sample(.symbol("video.fill", .red), .countdown(Date().addingTimeInterval(300), .white), "Design review", "10:00 to 10:30")
        case .shelf:
            center.expand(panel: .shelf)
        case .download:
            sample(.symbol("arrow.down.circle.fill", .blue), .ring(0.4, .blue), "Downloading sample.zip")
        case .notification:
            sample(.appIcon("com.apple.MobileSMS"), .dot(.red), "Messages", "See you at 6!")
        case .runaway:
            sample(.symbol("flame.fill", .red), .text("180%", .red), "Sample app is using a lot of CPU")
        case .inbox where IslandSettings.shared.config.inbox.askInIsland:
            // How a waiting question looks from outside. Only the look: nothing here can be answered.
            sample(.symbol("sparkle", AgentSession.Tool.claude.color), .symbol("hand.raised.fill", .orange),
                   "Sample: Claude wants to run a command", "sample-project")
        case .inbox:
            sample(.symbol("sparkles", .purple), .symbol("bell.fill", .purple), "Claude Code", "Needs your input")
        case .clipboard:
            sample(.symbol("circle.fill", .orange), .text("#FF8800", .white), "Colour #FF8800", "rgb(255, 136, 0)")
        case .watch:
            sample(.symbol("eye.circle.fill", .orange), .symbol("bell.fill", .orange), "Build log changed", "Xcode")
        case .agents:
            sample(.symbol("checkmark.circle.fill", .green), .symbol("sparkle", AgentSession.Tool.claude.color),
                   "Claude finished in sample-project", "12k tokens today")
        case .screenshot:
            sample(.symbol("camera.viewfinder", .white), .symbol("text.viewfinder", .white), "Screenshot", "Copy Text, Ask Claude or Shelf")
        }
    }
}
