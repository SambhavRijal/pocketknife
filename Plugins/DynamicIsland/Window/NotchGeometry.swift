import AppKit

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    var isBuiltIn: Bool { CGDisplayIsBuiltin(displayID) != 0 }
}

/// Where the hardware notch is on a screen, or where a pill would go on one without it.
struct NotchGeometry: Equatable {
    var screenFrame: CGRect
    var hasNotch: Bool
    /// The middle of the camera housing on screen, or of the screen without one.
    var notchMidX: CGFloat
    /// Width of the camera housing; 0 without a notch.
    var notchWidth: CGFloat
    /// Height of the menu bar (= the notch's height on notched screens).
    var barHeight: CGFloat

    static func of(_ screen: NSScreen) -> NotchGeometry {
        let frame = screen.frame
        let menuBar = max(frame.maxY - screen.visibleFrame.maxY, 0)
        let top = screen.safeAreaInsets.top
        if top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            // The two areas beside the camera housing; what's left between them is the notch.
            let width = frame.width - left.width - right.width
            return NotchGeometry(screenFrame: frame, hasNotch: true,
                                 notchMidX: frame.minX + left.width + width / 2,
                                 notchWidth: width, barHeight: top)
        }
        return NotchGeometry(screenFrame: frame, hasNotch: false, notchMidX: frame.midX, notchWidth: 0,
                             barHeight: menuBar > 0 ? menuBar : 24)
    }
}
