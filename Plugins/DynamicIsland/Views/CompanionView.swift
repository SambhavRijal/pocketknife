import AppKit
import SwiftUI

/// How the companion feels.
enum CompanionMood: Equatable {
    case idle, happy, cheer, surprised, sleepy, thinking, vibing, alert, asking

    static func `for`(_ activity: IslandActivity) -> CompanionMood {
        switch activity.kind {
        case .charging, .bluetooth: .happy
        case .lowBattery: .sleepy
        case .timer: activity.isCritical ? .cheer : .happy
        case .clipboard, .screenshot, .download: .surprised
        case .agents: activity.title.contains("finished") ? .cheer : .thinking
        case .inbox, .notification: .alert
        case .calendar, .watch, .runaway: .alert
        case .nowPlaying: .vibing
        default: .happy
        }
    }

    var tint: Color {
        switch self {
        case .idle, .happy: Color(red: 0.55, green: 0.78, blue: 1)
        case .cheer: Color(red: 1, green: 0.78, blue: 0.3)
        case .surprised: Color(red: 0.98, green: 0.6, blue: 0.8)
        case .sleepy: Color(red: 0.6, green: 0.6, blue: 0.7)
        case .thinking: Color(red: 0.85, green: 0.6, blue: 0.45)
        case .vibing: Color(red: 0.6, green: 0.9, blue: 0.7)
        case .asking: IslandTheme.attention
        case .alert: Color(red: 1, green: 0.55, blue: 0.4)
        }
    }
}

/// A small friend that pops out beside the island when something happens, looks at your
/// pointer, blinks, bounces to the music and cheers when a timer or an agent finishes.
/// It only animates while it's out.
struct CompanionView: View {
    let mood: CompanionMood
    let size: CGFloat
    /// Where the island sits on screen, so the eyes can look at the pointer.
    var anchor: CGPoint = .zero
    var still = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let look = Self.look(toward: NSEvent.mouseLocation, from: anchor)
            let blink = mood != .sleepy && t.truncatingRemainder(dividingBy: 3.7) < 0.12
            let bounce: CGFloat = switch mood {
            case .vibing: CGFloat(sin(t * 7.5)) * size * 0.08
            case .cheer: CGFloat(abs(sin(t * 9))) * -size * 0.16
            case .surprised: CGFloat(sin(t * 30)) * size * 0.02
            default: CGFloat(sin(t * 2)) * size * 0.025
            }
            creature(look: look, blink: blink, t: t)
                .offset(y: bounce)
                .rotationEffect(.degrees(mood == .vibing ? sin(t * 3.75) * 6 : 0))
        }
        .frame(width: size, height: size)
        .transition(.scale(scale: 0.2, anchor: .leading).combined(with: .opacity))
    }

    private func creature(look: CGSize, blink: Bool, t: Double) -> some View {
        let eye = size * 0.24
        return ZStack {
            // The body: a soft glowing blob.
            RoundedRectangle(cornerRadius: size * 0.42, style: .continuous)
                .fill(LinearGradient(colors: [mood.tint, mood.tint.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                .shadow(color: mood.tint.opacity(0.6), radius: size * 0.25)
            HStack(spacing: size * 0.14) {
                eyeView(size: eye, look: look, blink: blink)
                eyeView(size: eye, look: look, blink: blink)
            }
            .offset(y: -size * 0.06)
            mouth
                .offset(y: size * 0.22)
            if mood == .thinking {
                HStack(spacing: size * 0.06) {
                    ForEach(0..<3) { i in
                        Circle().fill(Color.white)
                            .frame(width: size * 0.09, height: size * 0.09)
                            .opacity(0.4 + 0.6 * max(0, sin(t * 6 - Double(i))))
                    }
                }
                .offset(x: size * 0.62, y: -size * 0.45)
            }
            if mood == .sleepy {
                Text("z")
                    .font(.system(size: size * 0.35, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.8))
                    .offset(x: size * 0.55, y: -size * 0.5 - CGFloat(t.truncatingRemainder(dividingBy: 2)) * size * 0.1)
            }
        }
    }

    @ViewBuilder
    private func eyeView(size eye: CGFloat, look: CGSize, blink: Bool) -> some View {
        switch mood {
        case .happy, .cheer, .vibing:
            // Smiling eyes: little arches.
            ArcShape(up: true)
                .stroke(Color.black.opacity(0.85), style: StrokeStyle(lineWidth: eye * 0.32, lineCap: .round))
                .frame(width: eye, height: eye * 0.5)
        case .sleepy:
            Capsule().fill(Color.black.opacity(0.8)).frame(width: eye, height: eye * 0.2)
        default:
            let open = mood == .surprised ? 1.25 : 1.0
            Ellipse()
                .fill(Color.white)
                .frame(width: eye * open, height: blink ? eye * 0.15 : eye * 1.2 * open)
                .overlay(
                    Circle().fill(Color.black)
                        .frame(width: eye * 0.55, height: eye * 0.55)
                        .offset(x: look.width * eye * 0.22, y: look.height * eye * 0.25)
                        .opacity(blink ? 0 : 1)
                )
        }
    }

    @ViewBuilder
    private var mouth: some View {
        switch mood {
        case .surprised, .alert:
            Ellipse().fill(Color.black.opacity(0.8)).frame(width: size * 0.16, height: size * 0.2)
        case .sleepy, .thinking:
            Capsule().fill(Color.black.opacity(0.7)).frame(width: size * 0.18, height: size * 0.05)
        default:
            ArcShape(up: false)
                .stroke(Color.black.opacity(0.8), style: StrokeStyle(lineWidth: size * 0.06, lineCap: .round))
                .frame(width: size * (mood == .cheer ? 0.34 : 0.24), height: size * 0.1)
        }
    }

    /// Unit direction from the companion to the pointer (screen coordinates, y up).
    private static func look(toward pointer: CGPoint, from anchor: CGPoint) -> CGSize {
        let dx = pointer.x - anchor.x, dy = pointer.y - anchor.y
        let length = max(1, (dx * dx + dy * dy).squareRoot())
        return CGSize(width: dx / length, height: -dy / length)
    }
}

/// Half an ellipse's outline: a smile (down) or a happy closed eye (up).
struct ArcShape: Shape {
    var up: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if up {
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY), control: CGPoint(x: rect.midX, y: rect.minY - rect.height))
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.midX, y: rect.maxY + rect.height))
        }
        return path
    }
}
