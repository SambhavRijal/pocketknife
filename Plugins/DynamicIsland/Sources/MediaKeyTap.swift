import AppKit
import ApplicationServices
import Observation
import PocketknifeKit

/// Catches the volume and brightness keys so the island can show its own HUD instead of the
/// system's. Needs Accessibility. Only the keys the settings ask for are taken; every other
/// key, and these keys when their HUD is off, pass straight through.
@Observable
@MainActor
final class MediaKeyTap: IslandSource {
    static let shared = MediaKeyTap()

    let name = "Volume & brightness keys"
    private(set) var status: SourceStatus = .off

    @ObservationIgnored private var tap: CFMachPort?
    @ObservationIgnored private var runLoopSource: CFRunLoopSource?

    // NX key types carried in system-defined events.
    private enum Key: Int {
        case soundUp = 0, soundDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7
    }

    private init() {}

    func start() {
        guard tap == nil else { return }
        guard AXIsProcessTrusted() else {
            status = .needsPermission("Accessibility")
            return
        }
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: mediaKeyCallback, userInfo: nil) else {
            status = .unavailable("Couldn't listen for keys")
            return
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        runLoopSource = source
        CGEvent.tapEnable(tap: tap, enable: true)
        status = .running
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        tap = nil
        runLoopSource = nil
        status = .off
    }

    fileprivate func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    /// Returns true when the key was handled (and so swallowed).
    fileprivate func handle(keyType: Int, isDown: Bool, flags: NSEvent.ModifierFlags) -> Bool {
        guard let key = Key(rawValue: keyType) else { return false }
        let settings = IslandSettings.shared
        let config = settings.config
        let fine = flags.contains(.option) && flags.contains(.shift)
        let step = Float(1 / max(4, config.hud.steps)) / (fine ? 4 : 1)

        switch key {
        case .soundUp, .soundDown, .mute:
            guard settings.isOn(.volumeHUD), config.hud.replaceSystemHUD else { return false }
            guard isDown else { return true }
            let device = AudioHUDSource.defaultOutput()
            if key == .mute {
                AudioHUDSource.setMuted(!AudioHUDSource.isMuted(device))
            } else {
                let current = AudioHUDSource.volume(device)
                AudioHUDSource.setVolume(current + (key == .soundUp ? step : -step))
            }
            if AudioHUDSource.shared.status != .running {
                AudioHUDSource.shared.showHUD(level: Double(AudioHUDSource.volume(device)),
                                              muted: AudioHUDSource.isMuted(device))
            }
            return true

        case .brightnessUp, .brightnessDown:
            guard settings.isOn(.brightnessHUD) else { return false }
            let mouse = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
            else { return false }
            if !screen.isBuiltIn, !config.hud.brightnessOnExternal { return false }
            let displays = PocketknifeHost.displays()
            guard let display = displays.first(where: { $0.id == screen.displayID }) else { return false }
            guard isDown else { return true }
            let target = max(0, min(1, display.level + Double(key == .brightnessUp ? step : -step)))
            _ = PocketknifeHost.setDisplayLevel(target, display.id)
            let symbol = target < 0.5 ? "sun.min.fill" : "sun.max.fill"
            IslandCenter.shared.show(IslandActivity(
                kind: .brightnessHUD, leading: .symbol(symbol, .white), trailing: .bar(target, .white),
                title: "\(display.name) \(Int((target * 100).rounded()))%"))
            return true
        }
    }
}

private func mediaKeyCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { MediaKeyTap.shared.reenable() }
        return Unmanaged.passUnretained(event)
    }
    guard type.rawValue == 14, let nsEvent = NSEvent(cgEvent: event), nsEvent.subtype.rawValue == 8 else {
        return Unmanaged.passUnretained(event)
    }
    let data = nsEvent.data1
    let keyType = (data & 0xFFFF_0000) >> 16
    let keyState = (data & 0xFF00) >> 8
    let isDown = keyState == 0x0A
    let flags = nsEvent.modifierFlags
    let handled = MainActor.assumeIsolated {
        MediaKeyTap.shared.handle(keyType: keyType, isDown: isDown, flags: flags)
    }
    return handled ? nil : Unmanaged.passUnretained(event)
}
