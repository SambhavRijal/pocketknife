import CoreGraphics
import PocketknifeKit

/// Software dimming for displays without hardware brightness control (most TVs, AirPlay and
/// Sidecar targets, monitors without DDC/CI): scales the display's gamma transfer table.
///
/// This darkens the picture, not the backlight. Tables are restored with ColorSync's own
/// settings by `restoreAll()`, which must run when the app quits.
@MainActor
enum GammaDimmer {
    /// Darkest factor the slider can reach, so a display can never go fully black.
    static let minimumFactor: Float = 0.12

    private struct Table {
        var red: [CGGammaValue]
        var green: [CGGammaValue]
        var blue: [CGGammaValue]
    }

    /// The table each display had before we first dimmed it.
    private static var originals: [CGDirectDisplayID: Table] = [:]

    /// Dims `display` to `level` (0...1). At 1 the original table is put back.
    static func apply(_ level: Double, to display: CGDirectDisplayID) {
        let clamped = min(max(level, 0), 1)
        if clamped >= 0.999 {
            restore(display)
            return
        }
        let original = originalTable(for: display)
        let factor = minimumFactor + (1 - minimumFactor) * Float(clamped)
        let red = original.red.map { $0 * factor }
        let green = original.green.map { $0 * factor }
        let blue = original.blue.map { $0 * factor }
        _ = CGSetDisplayTransferByTable(display, UInt32(red.count), red, green, blue)
    }

    /// Puts back the table `display` had before we dimmed it.
    static func restore(_ display: CGDirectDisplayID) {
        guard let table = originals[display] else { return }
        _ = CGSetDisplayTransferByTable(display, UInt32(table.red.count), table.red, table.green, table.blue)
    }

    /// Restores every display's ColorSync gamma and forgets the saved tables.
    static func restoreAll() {
        CGDisplayRestoreColorSyncSettings()
        originals.removeAll()
    }

    /// Drops the saved table of a display that went away.
    static func forget(_ display: CGDirectDisplayID) {
        originals[display] = nil
    }

    private static func originalTable(for display: CGDirectDisplayID) -> Table {
        if let table = originals[display] { return table }

        let capacity = max(CGDisplayGammaTableCapacity(display), 2)
        var red = [CGGammaValue](repeating: 0, count: Int(capacity))
        var green = [CGGammaValue](repeating: 0, count: Int(capacity))
        var blue = [CGGammaValue](repeating: 0, count: Int(capacity))
        var count: UInt32 = 0
        let table: Table
        if CGGetDisplayTransferByTable(display, capacity, &red, &green, &blue, &count) == .success, count > 1 {
            let size = Int(count)
            table = Table(red: Array(red.prefix(size)), green: Array(green.prefix(size)), blue: Array(blue.prefix(size)))
        } else {
            // Couldn't read the current table: assume a linear one.
            let size = 256
            let ramp = (0..<size).map { CGGammaValue($0) / CGGammaValue(size - 1) }
            table = Table(red: ramp, green: ramp, blue: ramp)
        }
        originals[display] = table
        return table
    }
}
