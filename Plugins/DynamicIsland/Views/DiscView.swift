import AppKit
import QuartzCore
import SwiftUI

/// The spinning record. Core Animation turns it in the window server, so it costs the app
/// nothing per frame. It slows to a stop when paused and carries on from the same angle.
struct DiscView: NSViewRepresentable {
    var artwork: NSImage?
    /// Shown in the middle when there's no artwork.
    var appIcon: NSImage?
    var tint: Color
    var isPlaying: Bool
    /// False with Reduce Motion: the record stays still.
    var canSpin: Bool

    func makeNSView(context: Context) -> DiscNSView { DiscNSView() }

    func updateNSView(_ view: DiscNSView, context: Context) {
        view.show(artwork: artwork, appIcon: appIcon, tint: NSColor(tint))
        view.setTurning(isPlaying && canSpin)
    }

    static func dismantleNSView(_ view: DiscNSView, coordinator: ()) {
        view.freeze()
    }
}

final class DiscNSView: NSView {
    private static let secondsPerTurn: Double = 8
    /// How far, and how long, it takes to get up to speed or to stop. At this distance the eased
    /// part meets the steady turn at the same speed, so there's no jerk.
    private static let easeAngle: CGFloat = 0.41
    private static let easeSeconds: Double = 0.9
    private static let turnKey = "turn"
    private static let easeKey = "ease"
    private static let anglePath = "transform.rotation.z"
    /// Where the record stopped, so opening the island again doesn't reset it.
    private static var restingAngle: CGFloat = 0

    /// Everything printed on the record; the only layer that turns.
    private let record = CALayer()
    private let picture = CALayer()
    private let icon = CALayer()
    private let grooves = CAShapeLayer()
    private let label = CAShapeLayer()
    private let hole = CAShapeLayer()
    /// Light and rim stay still over the moving record: that's what makes it look real.
    private let sheen = CAGradientLayer()
    private let rim = CAShapeLayer()

    private var wantsTurning = false
    private var angle: CGFloat = DiscNSView.restingAngle
    private var startedTurning: CFTimeInterval = 0
    private var shownArtwork: NSImage?
    private var shownIcon: NSImage?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Clicks belong to the button drawn over the record.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: - Drawing

    private func build() {
        record.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        record.masksToBounds = true
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        icon.contentsGravity = .resizeAspect
        grooves.fillColor = nil
        grooves.strokeColor = NSColor.black.withAlphaComponent(0.18).cgColor
        grooves.lineWidth = 0.5
        label.fillColor = NSColor.black.cgColor
        hole.fillColor = NSColor(red: 1, green: 0.97, blue: 0.93, alpha: 0.5).cgColor
        for part in [picture, icon, grooves, label, hole] { record.addSublayer(part) }

        sheen.type = .conic
        sheen.startPoint = CGPoint(x: 0.5, y: 0.5)
        sheen.endPoint = CGPoint(x: 0.5, y: 1)
        sheen.colors = [0, 0.16, 0, 0, 0.16, 0].map { NSColor.white.withAlphaComponent($0).cgColor }
        sheen.masksToBounds = true
        rim.fillColor = nil
        rim.strokeColor = NSColor.black.withAlphaComponent(0.5).cgColor
        rim.lineWidth = 1.5
        for part in [record, sheen, rim] { layer?.addSublayer(part) }
    }

    override func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height)
        guard side > 0 else { return }
        let square = CGRect(x: 0, y: 0, width: side, height: side)
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        let unit = side / 112

        withoutAnimation {
            for part in [record, sheen, rim] as [CALayer] {
                part.bounds = square
                part.position = middle
            }
            record.cornerRadius = side / 2
            sheen.cornerRadius = side / 2
            for part in [picture, grooves, label, hole] as [CALayer] { part.frame = square }
            icon.bounds = CGRect(x: 0, y: 0, width: 40 * unit, height: 40 * unit)
            icon.position = CGPoint(x: side / 2, y: side / 2)

            let rings = CGMutablePath()
            for diameter in [40, 62, 84] as [CGFloat] { rings.addEllipse(in: Self.circle(diameter * unit, in: square)) }
            grooves.path = rings
            label.path = CGPath(ellipseIn: Self.circle(24 * unit, in: square), transform: nil)
            hole.path = CGPath(ellipseIn: Self.circle(6 * unit, in: square), transform: nil)
            rim.path = CGPath(ellipseIn: square.insetBy(dx: 0.75, dy: 0.75), transform: nil)
            applyAngle()
        }
    }

    private static func circle(_ diameter: CGFloat, in square: CGRect) -> CGRect {
        CGRect(x: square.midX - diameter / 2, y: square.midY - diameter / 2, width: diameter, height: diameter)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        withoutAnimation {
            for part in [record, picture, icon, grooves, label, hole, sheen, rim] as [CALayer] {
                part.contentsScale = scale
            }
        }
    }

    func show(artwork: NSImage?, appIcon: NSImage?, tint: NSColor) {
        withoutAnimation {
            record.backgroundColor = artwork == nil ? tint.withAlphaComponent(0.35).cgColor : NSColor.black.cgColor
            label.isHidden = artwork == nil
            hole.isHidden = artwork == nil
            icon.isHidden = artwork != nil
        }
        if artwork !== shownArtwork {
            // A new song fades in without disturbing the turn.
            if shownArtwork != nil, window != nil {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.3
                picture.add(fade, forKey: "artwork")
            }
            shownArtwork = artwork
            withoutAnimation { picture.contents = artwork }
        }
        if appIcon !== shownIcon {
            shownIcon = appIcon
            withoutAnimation { icon.contents = appIcon }
        }
    }

    // MARK: - Turning

    func setTurning(_ turning: Bool) {
        guard turning != wantsTurning else { return }
        wantsTurning = turning
        guard window != nil else { return }
        if turning { startTurning() } else { slowDown() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { freeze() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, wantsTurning { startTurning() }
    }

    /// Stops at once where it is. Nothing may keep animating off screen.
    func freeze() {
        angle = visibleAngle
        record.removeAllAnimations()
        withoutAnimation { applyAngle() }
        Self.restingAngle = angle
    }

    // AppKit layers have y up, so clockwise is a falling angle.
    private func startTurning() {
        let from = visibleAngle
        record.removeAllAnimations()
        angle = from - Self.easeAngle
        withoutAnimation { applyAngle() }

        let now = record.convertTime(CACurrentMediaTime(), from: nil)
        startedTurning = now
        add(from: from, to: angle, seconds: Self.easeSeconds, curve: .easeIn, begin: now, key: Self.easeKey)

        let turn = CABasicAnimation(keyPath: Self.anglePath)
        turn.fromValue = angle
        turn.toValue = angle - 2 * CGFloat.pi
        turn.duration = Self.secondsPerTurn
        turn.repeatCount = .infinity
        turn.beginTime = now + Self.easeSeconds
        turn.timingFunction = CAMediaTimingFunction(name: .linear)
        record.add(turn, forKey: Self.turnKey)
    }

    private func slowDown() {
        let from = visibleAngle
        let now = record.convertTime(CACurrentMediaTime(), from: nil)
        // Paused while still getting up to speed: it has less way to go.
        let speed = min(1, max(0, (now - startedTurning) / Self.easeSeconds))
        record.removeAllAnimations()
        angle = from - Self.easeAngle * CGFloat(speed)
        withoutAnimation { applyAngle() }
        add(from: from, to: angle, seconds: Self.easeSeconds, curve: .easeOut, begin: now, key: Self.easeKey)
        Self.restingAngle = angle
    }

    private func add(from: CGFloat, to: CGFloat, seconds: Double, curve: CAMediaTimingFunctionName,
                     begin: CFTimeInterval, key: String) {
        let ease = CABasicAnimation(keyPath: Self.anglePath)
        ease.fromValue = from
        ease.toValue = to
        ease.duration = seconds
        ease.beginTime = begin
        ease.timingFunction = CAMediaTimingFunction(name: curve)
        record.add(ease, forKey: key)
    }

    /// The angle on screen right now, in the middle of an animation or not.
    private var visibleAngle: CGFloat {
        guard record.animationKeys()?.isEmpty == false,
              let shown = record.presentation()?.value(forKeyPath: Self.anglePath) as? NSNumber else { return angle }
        return CGFloat(shown.doubleValue)
    }

    private func applyAngle() {
        record.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
    }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
