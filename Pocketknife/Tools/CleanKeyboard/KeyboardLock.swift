import CoreGraphics
import Foundation
import PocketknifeKit

/// Swallows every keyboard event (keys, modifiers, media/brightness keys) with a
/// CGEventTap. Needs Accessibility permission. Mouse and trackpad keep working.
final class KeyboardLock {
    static let shared = KeyboardLock()

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    var isLocked: Bool { tap != nil }

    private init() {}

    /// Returns `false` if macOS refused the event tap (usually: no Accessibility access).
    @discardableResult
    func lock() -> Bool {
        if tap != nil { return true }

        var mask: CGEventMask = 0
        for type in [CGEventType.keyDown, .keyUp, .flagsChanged] {
            mask |= CGEventMask(1) << CGEventMask(type.rawValue)
        }
        mask |= CGEventMask(1) << 14 // NX_SYSDEFINED: volume, brightness, media keys

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            // macOS disables a tap that is too slow or after secure input; turn it back on.
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let userInfo {
                    let lock = Unmanaged<KeyboardLock>.fromOpaque(userInfo).takeUnretainedValue()
                    if let tap = lock.tap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                }
                return Unmanaged.passUnretained(event)
            }
            return nil // swallow the key event
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.runLoopSource = source
        return true
    }

    func unlock() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        CFMachPortInvalidate(tap)
        self.tap = nil
        self.runLoopSource = nil
    }
}
