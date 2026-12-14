import CoreGraphics
import Foundation
import PocketknifeKit

/// Hardware brightness for Apple panels — the built-in display, and Apple external displays
/// such as the Studio Display or Pro Display XDR — through the private DisplayServices framework.
///
/// The functions are looked up at runtime with dlsym, so nothing breaks at build or launch time
/// if Apple removes them; every call simply reports "not available" and the caller falls back.
enum DisplayServicesBridge {
    private typealias GetBrightness = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (UInt32, Float) -> Int32
    private typealias CanChangeBrightness = @convention(c) (UInt32) -> Bool

    private struct Functions {
        let get: GetBrightness
        let set: SetBrightness
        let canChange: CanChangeBrightness?
    }

    private static let functions: Functions? = {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let handle = dlopen(path, RTLD_LAZY),
              let getSymbol = dlsym(handle, "DisplayServicesGetBrightness"),
              let setSymbol = dlsym(handle, "DisplayServicesSetBrightness")
        else { return nil }
        let canChange = dlsym(handle, "DisplayServicesCanChangeBrightness")
            .map { unsafeBitCast($0, to: CanChangeBrightness.self) }
        return Functions(get: unsafeBitCast(getSymbol, to: GetBrightness.self),
                         set: unsafeBitCast(setSymbol, to: SetBrightness.self),
                         canChange: canChange)
    }()

    static var isAvailable: Bool { functions != nil }

    /// True when DisplayServices can drive this display's backlight and answers a read.
    static func canControl(_ display: CGDirectDisplayID) -> Bool {
        guard let functions = functions else { return false }
        if let canChange = functions.canChange, !canChange(display) { return false }
        return brightness(of: display) != nil
    }

    /// Current backlight level, 0...1.
    static func brightness(of display: CGDirectDisplayID) -> Double? {
        guard let functions = functions else { return nil }
        var value: Float = 0
        guard functions.get(display, &value) == 0, value.isFinite else { return nil }
        return Double(min(max(value, 0), 1))
    }

    /// Sets the backlight level, 0...1. Returns false if the call failed.
    @discardableResult
    static func setBrightness(_ level: Double, of display: CGDirectDisplayID) -> Bool {
        guard let functions = functions else { return false }
        let clamped = Float(min(max(level, 0), 1))
        return functions.set(display, clamped) == 0
    }
}
