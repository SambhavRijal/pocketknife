import AppKit
import Observation
import SwiftUI
import PocketknifeKit

/// Picks a pixel with the system magnifier loupe and keeps the last 10 colors.
@Observable
@MainActor
final class ColorPickerTool {
    static let shared = ColorPickerTool()

    private static let historyKey = "colorPicker.history"
    private static let historyLimit = 10

    /// Newest first.
    private(set) var history: [PickedColor] {
        didSet { save() }
    }

    /// The swatch whose formats are shown in the popover.
    var selected: PickedColor?

    @ObservationIgnored private var sampler: NSColorSampler?

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.historyKey),
           let saved = try? JSONDecoder().decode([PickedColor].self, from: data) {
            history = saved
        } else {
            history = []
        }
    }

    func pick() {
        let sampler = NSColorSampler()
        self.sampler = sampler
        sampler.show { [weak self] color in
            MainActor.assumeIsolated {
                self?.finish(color)
            }
        }
    }

    func copy(_ color: PickedColor, as format: PickedColor.Format) {
        let value = format.string(for: color)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        Toast.shared.show("Copied \(format.rawValue)", message: value, swatch: color.color)
    }

    func clearHistory() {
        history = []
        selected = nil
    }

    private func finish(_ color: NSColor?) {
        sampler = nil
        guard let color, let picked = PickedColor(color) else { return } // nil = user pressed Esc
        history.removeAll { $0 == picked }
        history.insert(picked, at: 0)
        if history.count > Self.historyLimit {
            history.removeLast(history.count - Self.historyLimit)
        }
        selected = picked
        copy(picked, as: .hex)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: Self.historyKey)
        }
    }
}
