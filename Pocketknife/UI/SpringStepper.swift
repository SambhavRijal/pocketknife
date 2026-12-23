import AppKit
import PocketknifeKit
import SwiftUI

/// Moves a number to a new value with the shared spring, one real step per screen refresh.
///
/// SwiftUI animations can't resize a window: it would jump to the final size at once. So whatever
/// the menu's window follows (its height, the stat tabs' fold) is stepped here instead. A new
/// target picks up the current speed, so changing your mind half-way doesn't jerk.
@MainActor
final class SpringStepper: NSObject {
    private let spring = PKMotion.shiftSpring
    private var link: CADisplayLink?
    private var start = 0.0
    private var target = 0.0
    private var startVelocity = 0.0
    private var began = 0.0
    private var step: ((CGFloat) -> Void)?
    private var done: (() -> Void)?

    var isRunning: Bool { link != nil }

    func run(from current: CGFloat, to goal: CGFloat, step: @escaping (CGFloat) -> Void, done: (() -> Void)? = nil) {
        let now = CACurrentMediaTime()
        startVelocity = isRunning ? spring.velocity(target: target - start, initialVelocity: startVelocity, time: now - began) : 0
        stop()
        guard !PKMotion.reduceMotion, abs(goal - current) > 0.001, let screen = NSScreen.main else {
            step(goal)
            done?()
            return
        }
        start = Double(current)
        target = Double(goal)
        began = now
        self.step = step
        self.done = done
        let link = screen.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        // The link stops with its display; finish anyway if that one is unplugged half-way.
        DispatchQueue.main.asyncAfter(deadline: .now() + spring.duration * 2 + 0.2) { [weak self, weak link] in
            guard let self, let link, self.link === link else { return }
            self.tick()
        }
    }

    func stop() {
        link?.invalidate()
        link = nil
        step = nil
        done = nil
    }

    @objc private func tick() {
        let time = CACurrentMediaTime() - began
        let distance = target - start
        let step = step, done = done
        // Twice the spring's duration: what's left by then is far less than a pixel.
        if time >= spring.duration * 2 {
            stop()
            step?(CGFloat(target))
            done?()
        } else {
            step?(CGFloat(start + spring.value(target: distance, initialVelocity: startVelocity, time: time)))
        }
    }
}
