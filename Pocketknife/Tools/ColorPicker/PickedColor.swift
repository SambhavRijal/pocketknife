import AppKit
import SwiftUI
import PocketknifeKit

/// A color picked from the screen, stored as sRGB components (0...1).
struct PickedColor: Codable, Hashable, Identifiable {
    let red: Double
    let green: Double
    let blue: Double

    var id: String { hex }

    init?(_ color: NSColor) {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        red = min(max(Double(srgb.redComponent), 0), 1)
        green = min(max(Double(srgb.greenComponent), 0), 1)
        blue = min(max(Double(srgb.blueComponent), 0), 1)
    }

    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue)
    }

    private var r255: Int { Int((red * 255).rounded()) }
    private var g255: Int { Int((green * 255).rounded()) }
    private var b255: Int { Int((blue * 255).rounded()) }

    var hex: String {
        String(format: "#%02X%02X%02X", r255, g255, b255)
    }

    var rgb: String {
        "rgb(\(r255), \(g255), \(b255))"
    }

    var hsl: String {
        let maxV = max(red, green, blue)
        let minV = min(red, green, blue)
        let lightness = (maxV + minV) / 2
        let delta = maxV - minV
        var hue = 0.0
        var saturation = 0.0
        if delta > 0 {
            saturation = lightness > 0.5 ? delta / (2 - maxV - minV) : delta / (maxV + minV)
            if maxV == red {
                hue = (green - blue) / delta + (green < blue ? 6 : 0)
            } else if maxV == green {
                hue = (blue - red) / delta + 2
            } else {
                hue = (red - green) / delta + 4
            }
            hue *= 60
        }
        return "hsl(\(Int(hue.rounded())), \(Int((saturation * 100).rounded()))%, \(Int((lightness * 100).rounded()))%)"
    }

    var swiftUI: String {
        String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", red, green, blue)
    }

    enum Format: String, CaseIterable, Identifiable {
        case hex = "HEX"
        case rgb = "RGB"
        case hsl = "HSL"
        case swiftUI = "SwiftUI"

        var id: String { rawValue }

        func string(for color: PickedColor) -> String {
            switch self {
            case .hex: color.hex
            case .rgb: color.rgb
            case .hsl: color.hsl
            case .swiftUI: color.swiftUI
            }
        }
    }
}
