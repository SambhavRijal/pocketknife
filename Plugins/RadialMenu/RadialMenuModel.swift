import AppKit
import SwiftUI
import PocketknifeKit

// Data behind the radial menu: what each slot does, how it looks, and how the
// menu is opened. Everything here is plain `Codable` values so the slot list can
// be saved to UserDefaults as JSON.

/// How the radial menu is opened.
enum RadialTrigger: String, CaseIterable, Identifiable, Codable {
    case mouseButton
    case keyboardShortcut

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mouseButton: "Hold a mouse button"
        case .keyboardShortcut: "Hold a keyboard shortcut"
        }
    }
}

/// Extra mouse buttons that can open the menu (CGEvent button numbers).
enum RadialMouseButton: Int, CaseIterable, Identifiable, Codable {
    case middle = 2
    case back = 3
    case forward = 4

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .middle: "Middle button"
        case .back: "Back button (4)"
        case .forward: "Forward button (5)"
        }
    }
}

/// What kind of thing a slot does.
enum RadialActionKind: String, CaseIterable, Identifiable, Codable {
    case tool
    case media
    case screenshot
    case openApp
    case openFile
    case openURL
    case shell
    case brightness
    case appVolume

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tool: "Pocketknife tool"
        case .media: "Media key"
        case .screenshot: "Screenshot"
        case .openApp: "Open app"
        case .openFile: "Open file or folder"
        case .openURL: "Open URL"
        case .shell: "Run shell command"
        case .brightness: "Display brightness"
        case .appVolume: "App volume"
        }
    }

    var symbol: String {
        switch self {
        case .tool: "wrench.and.screwdriver"
        case .media: "playpause"
        case .screenshot: "camera.viewfinder"
        case .openApp: "app.dashed"
        case .openFile: "folder"
        case .openURL: "link"
        case .shell: "terminal"
        case .brightness: "sun.max"
        case .appVolume: "slider.vertical.3"
        }
    }
}

/// What a display-brightness slot does to its monitor.
enum RadialBrightnessMode: String, CaseIterable, Identifiable, Codable {
    /// Black the display out; choose it again to bring back the brightness it had.
    case toggleOff
    case up
    case down
    case full

    var id: String { rawValue }

    var title: String {
        switch self {
        case .toggleOff: "Turn off / back on"
        case .up: "Brighter (+10%)"
        case .down: "Dimmer (−10%)"
        case .full: "Full brightness"
        }
    }

    var symbol: String {
        switch self {
        case .toggleOff: "display"
        case .up: "sun.max.fill"
        case .down: "sun.min.fill"
        case .full: "sun.max.circle.fill"
        }
    }
}

/// What an app-volume slot does to its app.
enum RadialAppVolumeMode: String, CaseIterable, Identifiable, Codable {
    case toggleMute
    case up
    case down
    case reset

    var id: String { rawValue }

    var title: String {
        switch self {
        case .toggleMute: "Mute / unmute"
        case .up: "Louder (+10%)"
        case .down: "Quieter (−10%)"
        case .reset: "Back to 100%"
        }
    }

    var symbol: String {
        switch self {
        case .toggleMute: "speaker.slash.fill"
        case .up: "speaker.plus.fill"
        case .down: "speaker.minus.fill"
        case .reset: "speaker.wave.2.fill"
        }
    }
}

/// Media keys the menu can press, posted as system-defined (NX) key events.
enum RadialMediaKey: String, CaseIterable, Identifiable, Codable {
    case playPause
    case next
    case previous
    case volumeUp
    case volumeDown
    case mute

    var id: String { rawValue }

    var title: String {
        switch self {
        case .playPause: "Play/Pause"
        case .next: "Next Track"
        case .previous: "Previous Track"
        case .volumeUp: "Volume Up"
        case .volumeDown: "Volume Down"
        case .mute: "Mute"
        }
    }

    var symbol: String {
        switch self {
        case .playPause: "playpause.fill"
        case .next: "forward.fill"
        case .previous: "backward.fill"
        case .volumeUp: "speaker.wave.3.fill"
        case .volumeDown: "speaker.wave.1.fill"
        case .mute: "speaker.slash.fill"
        }
    }

    /// `NX_KEYTYPE_*` from IOKit's ev_keymap.h. Next/previous use FAST/REWIND,
    /// which is what the keyboard's own media keys send.
    var keyType: Int {
        switch self {
        case .volumeUp: 0   // NX_KEYTYPE_SOUND_UP
        case .volumeDown: 1 // NX_KEYTYPE_SOUND_DOWN
        case .mute: 7       // NX_KEYTYPE_MUTE
        case .playPause: 16 // NX_KEYTYPE_PLAY
        case .next: 19      // NX_KEYTYPE_FAST
        case .previous: 20  // NX_KEYTYPE_REWIND
        }
    }
}

/// Ways to take a screenshot from the menu.
enum RadialScreenshotMode: String, CaseIterable, Identifiable, Codable {
    case selectionToClipboard
    case selectionToDesktop
    case screenshotApp

    var id: String { rawValue }

    var title: String {
        switch self {
        case .selectionToClipboard: "Select area → clipboard"
        case .selectionToDesktop: "Select area → Desktop"
        case .screenshotApp: "Open the Screenshot toolbar"
        }
    }
}

/// Colours a slot can use. `automatic` picks one that fits the action
/// (a tool's own tint, pink for media, …).
enum RadialColor: String, CaseIterable, Identifiable, Codable {
    case automatic
    case blue, indigo, purple, pink, red, orange, yellow, green, mint, teal, cyan, gray

    var id: String { rawValue }

    var title: String {
        self == .automatic ? "Automatic" : rawValue.capitalized
    }

    /// `nil` for `.automatic`.
    var color: Color? {
        switch self {
        case .automatic: nil
        case .blue: .blue
        case .indigo: .indigo
        case .purple: .purple
        case .pink: .pink
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .mint: .mint
        case .teal: .teal
        case .cyan: .cyan
        case .gray: .gray
        }
    }
}

/// One button on the ring.
struct RadialSlot: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var symbol: String
    var color: RadialColor = .automatic
    var kind: RadialActionKind
    /// `ToolID.rawValue`, for `.tool`.
    var tool: String = ToolID.grabText.rawValue
    var media: RadialMediaKey = .playPause
    var screenshot: RadialScreenshotMode = .selectionToClipboard
    var brightness: RadialBrightnessMode = .toggleOff
    var appVolume: RadialAppVolumeMode = .toggleMute
    /// App/file path, URL or shell command, depending on `kind`. For `.brightness` the display's
    /// name, for `.appVolume` the app's bundle ID; empty = the display under the pointer /
    /// the frontmost app.
    var target: String = ""

    init(kind: RadialActionKind, title: String = "", symbol: String = "") {
        self.kind = kind
        self.title = title
        self.symbol = symbol
        if title.isEmpty { self.title = defaultTitle }
        if symbol.isEmpty { self.symbol = defaultSymbol }
    }

    static func tool(_ tool: ToolID) -> RadialSlot {
        var slot = RadialSlot(kind: .tool, title: tool.title, symbol: tool.symbol)
        slot.tool = tool.rawValue
        return slot
    }

    static func media(_ key: RadialMediaKey) -> RadialSlot {
        var slot = RadialSlot(kind: .media, title: key.title, symbol: key.symbol)
        slot.media = key
        return slot
    }

    /// The slots a fresh install starts with (fresh IDs each time).
    static var defaults: [RadialSlot] {
        [
            .tool(.grabText),
            .tool(.colorPicker),
            RadialSlot(kind: .screenshot),
            .media(.previous),
            .media(.playPause),
            .media(.next),
        ]
    }

    // MARK: Derived values

    var toolID: ToolID? { ToolID(rawValue: tool) }

    var defaultTitle: String {
        switch kind {
        case .tool: toolID?.title ?? "Tool"
        case .media: media.title
        case .screenshot: "Screenshot"
        case .openApp:
            target.isEmpty ? "Open App" : URL(fileURLWithPath: target).deletingPathExtension().lastPathComponent
        case .openFile:
            target.isEmpty ? "Open" : URL(fileURLWithPath: target).lastPathComponent
        case .openURL:
            URL(string: target)?.host ?? "Open URL"
        case .shell: "Run Command"
        case .brightness: brightnessTitle
        case .appVolume: appVolumeTitle
        }
    }

    private var brightnessTitle: String {
        switch brightness {
        case .toggleOff: return target.isEmpty ? "Display Off/On" : "\(target) Off/On"
        case .up: return target.isEmpty ? "Brighter" : "\(target) +"
        case .down: return target.isEmpty ? "Dimmer" : "\(target) −"
        case .full: return target.isEmpty ? "Full Brightness" : "\(target) 100%"
        }
    }

    private var appVolumeTitle: String {
        let app = target.isEmpty ? "App" : Self.appName(for: target)
        switch appVolume {
        case .toggleMute: return target.isEmpty ? "Mute Front App" : "Mute \(app)"
        case .up: return "\(app) Louder"
        case .down: return "\(app) Quieter"
        case .reset: return "\(app) 100%"
        }
    }

    var defaultSymbol: String {
        switch kind {
        case .tool: toolID?.symbol ?? "wrench.and.screwdriver"
        case .media: media.symbol
        case .screenshot: screenshot == .screenshotApp ? "camera.on.rectangle" : "camera.viewfinder"
        case .openApp: "app.dashed"
        case .openFile:
            target.isEmpty || target.hasSuffix("/") || Self.isDirectory(target) ? "folder.fill" : "doc.fill"
        case .openURL: "link"
        case .shell: "terminal.fill"
        case .brightness: brightness.symbol
        case .appVolume: appVolume.symbol
        }
    }

    var displayColor: Color {
        if let color = color.color { return color }
        switch kind {
        case .tool: return toolID?.tint ?? .blue
        case .media: return .pink
        case .screenshot: return .teal
        case .openApp: return .blue
        case .openFile: return .orange
        case .openURL: return .indigo
        case .shell: return .gray
        case .brightness: return .yellow
        case .appVolume: return .purple
        }
    }

    /// The symbol to draw; falls back when the stored name isn't a real SF Symbol.
    var displaySymbol: String {
        Self.isValidSymbol(symbol) ? symbol : "questionmark"
    }

    /// One-line description for the settings list.
    var subtitle: String {
        switch kind {
        case .tool: toolID.map { "Tool · \($0.title)" } ?? "Tool · missing"
        case .media: "Media key · \(media.title)"
        case .screenshot: screenshot.title
        case .openApp: target.isEmpty ? "No app chosen" : target
        case .openFile: target.isEmpty ? "Nothing chosen" : target
        case .openURL: target.isEmpty ? "No URL" : target
        case .shell: target.isEmpty ? "No command" : "$ " + target
        case .brightness: "\(brightness.title) · \(target.isEmpty ? "display under the pointer" : target)"
        case .appVolume: "\(appVolume.title) · \(target.isEmpty ? "frontmost app" : Self.appName(for: target))"
        }
    }

    /// An app's name from its bundle ID (running or installed), falling back to the ID.
    static func appName(for bundleID: String) -> String {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           let name = running.localizedName {
            return name
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return bundleID
    }

    static func isValidSymbol(_ name: String) -> Bool {
        !name.isEmpty && NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    // MARK: Editing helpers (reset title/icon/colour to fit the new action)

    mutating func setKind(_ newKind: RadialActionKind) {
        guard newKind != kind else { return }
        kind = newKind
        target = ""
        resetAppearance()
    }

    mutating func setTool(_ id: String) {
        tool = id
        resetAppearance()
    }

    mutating func setMedia(_ key: RadialMediaKey) {
        media = key
        resetAppearance()
    }

    mutating func setScreenshot(_ mode: RadialScreenshotMode) {
        screenshot = mode
        resetAppearance()
    }

    mutating func setBrightness(_ mode: RadialBrightnessMode) {
        brightness = mode
        resetAppearance()
    }

    mutating func setAppVolume(_ mode: RadialAppVolumeMode) {
        appVolume = mode
        resetAppearance()
    }

    /// For app/file pickers: picking a new target renames the slot after it.
    mutating func setPickedTarget(_ path: String) {
        target = path
        resetAppearance()
    }

    mutating func resetAppearance() {
        title = defaultTitle
        symbol = defaultSymbol
        color = .automatic
    }

    // MARK: Codable (tolerant of missing keys so older saves keep loading)

    private enum CodingKeys: String, CodingKey {
        case id, title, symbol, color, kind, tool, media, screenshot, brightness, appVolume, target
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        kind = (try? c.decode(RadialActionKind.self, forKey: .kind)) ?? .tool
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        symbol = (try? c.decode(String.self, forKey: .symbol)) ?? ""
        color = (try? c.decode(RadialColor.self, forKey: .color)) ?? .automatic
        tool = (try? c.decode(String.self, forKey: .tool)) ?? ToolID.grabText.rawValue
        media = (try? c.decode(RadialMediaKey.self, forKey: .media)) ?? .playPause
        screenshot = (try? c.decode(RadialScreenshotMode.self, forKey: .screenshot)) ?? .selectionToClipboard
        brightness = (try? c.decode(RadialBrightnessMode.self, forKey: .brightness)) ?? .toggleOff
        appVolume = (try? c.decode(RadialAppVolumeMode.self, forKey: .appVolume)) ?? .toggleMute
        target = (try? c.decode(String.self, forKey: .target)) ?? ""
        if title.isEmpty { title = defaultTitle }
        if symbol.isEmpty { symbol = defaultSymbol }
    }
}

/// Sizes and angles of the ring, shared by the overlay, the preview and hit-testing.
/// Angles are in radians in SwiftUI coordinates (y down): slot 0 sits at the top,
/// and the rest follow clockwise.
enum RadialGeometry {
    static let diameter: CGFloat = 212
    static let radius: CGFloat = diameter / 2
    /// Centre button.
    static let centerDiameter: CGFloat = 42
    /// Releasing closer than this to the centre cancels.
    static let deadZone: CGFloat = 26
    /// Distance from the centre to each action button.
    /// Keeps the largest buttons, pointed at, clear of the rim and of each other.
    static let orbit: CGFloat = 71
    static let buttonDiameter: CGFloat = 38
    static let wedgeInner: CGFloat = centerDiameter / 2 + 6
    static let wedgeOuter: CGFloat = radius - 5
    /// A little past the rim still counts, so a quick flick doesn't miss; beyond this it cancels.
    static let outerReach: CGFloat = radius + 50
    /// The overlay window: the ring plus room for the title label and shadow.
    static let panelSize: CGFloat = diameter + 90

    /// Space kept between the ring and the edge of the screen.
    static let screenMargin: CGFloat = 8
    /// Distance from the ring's centre to the middle of the label above or below it.
    static let labelOffset: CGFloat = radius + 22
    /// What the label needs past the ring, so it isn't cut off either.
    static let labelRoom: CGFloat = 36

    /// The ring's centre for a press at `point`: the point itself, or as near to it as the whole
    /// ring fits in `area` (Cocoa coordinates).
    static func center(for point: CGPoint, in area: CGRect) -> CGPoint {
        let reach = radius + screenMargin
        guard area.width >= reach * 2, area.height >= reach * 2 else { return CGPoint(x: area.midX, y: area.midY) }
        return CGPoint(x: min(max(point.x, area.minX + reach), area.maxX - reach),
                       y: min(max(point.y, area.minY + reach), area.maxY - reach))
    }

    /// Whether the label goes above the ring because there's no room for it below.
    static func labelGoesAbove(center: CGPoint, in area: CGRect) -> Bool {
        center.y - radius - labelRoom < area.minY
    }

    static func step(count: Int) -> Double {
        2 * .pi / Double(max(count, 1))
    }

    static func angle(for index: Int, count: Int) -> Double {
        -Double.pi / 2 + Double(index) * step(count: count)
    }

    static func offset(for index: Int, count: Int) -> CGSize {
        let a = angle(for: index, count: count)
        return CGSize(width: orbit * CGFloat(cos(a)), height: orbit * CGFloat(sin(a)))
    }

    /// Which slot an offset from the centre (SwiftUI coordinates, y down) points at.
    static func index(dx: CGFloat, dy: CGFloat, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let distance = hypot(dx, dy)
        guard distance > deadZone, distance < outerReach else { return nil }
        var a = atan2(Double(dy), Double(dx)) + .pi / 2 // 0 = straight up, clockwise
        let full = 2 * Double.pi
        a = a.truncatingRemainder(dividingBy: full)
        if a < 0 { a += full }
        let s = step(count: count)
        return Int(((a + s / 2) / s).rounded(.down)) % count
    }
}

// MARK: - Look

/// What sits behind the action buttons.
enum RadialBackground: String, CaseIterable, Identifiable {
    /// A frosted disc, like a menu.
    case disc
    /// Just a thin circle outline.
    case outline
    /// Nothing: the buttons float on their own, each with its own frosted backdrop.
    case none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .disc: "Disc"
        case .outline: "Outline"
        case .none: "None"
        }
    }
}

/// How each action button is drawn.
enum RadialButtonStyle: String, CaseIterable, Identifiable {
    /// Quiet grey circles; the pointed-at one fills with the accent colour.
    case monochrome
    /// A light wash of the action's colour, with the symbol in that colour.
    case tinted
    /// Solid circles in the action's colour with a white symbol.
    case solid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .monochrome: "Monochrome"
        case .tinted: "Tinted"
        case .solid: "Solid"
        }
    }
}

/// How the radial menu looks. Read by the overlay and the Settings preview; saved to UserDefaults.
@Observable
@MainActor
final class RadialAppearance {
    static let shared = RadialAppearance()
    static let buttonScaleRange: ClosedRange<Double> = 0.8...1.25

    private enum Keys {
        static let background = "radial.look.background"
        static let buttonStyle = "radial.look.buttonStyle"
        static let buttonScale = "radial.look.buttonScale"
        static let showsCenter = "radial.look.showsCenter"
        static let showsLabel = "radial.look.showsLabel"
        static let showsWedge = "radial.look.showsWedge"
    }

    var background: RadialBackground {
        didSet { UserDefaults.standard.set(background.rawValue, forKey: Keys.background) }
    }

    var buttonStyle: RadialButtonStyle {
        didSet { UserDefaults.standard.set(buttonStyle.rawValue, forKey: Keys.buttonStyle) }
    }

    /// 1 = the standard button size.
    var buttonScale: Double {
        didSet { UserDefaults.standard.set(buttonScale, forKey: Keys.buttonScale) }
    }

    /// The Pocketknife button in the middle. Letting go there still cancels when it's hidden.
    var showsCenter: Bool {
        didSet { UserDefaults.standard.set(showsCenter, forKey: Keys.showsCenter) }
    }

    /// The pointed-at action's name under the ring.
    var showsLabel: Bool {
        didSet { UserDefaults.standard.set(showsLabel, forKey: Keys.showsLabel) }
    }

    /// The soft wash on the pointed-at wedge (only drawn over a disc or outline).
    var showsWedge: Bool {
        didSet { UserDefaults.standard.set(showsWedge, forKey: Keys.showsWedge) }
    }

    var isDefault: Bool {
        background == .disc && buttonStyle == .monochrome && buttonScale == 1
            && showsCenter && showsLabel && showsWedge
    }

    private init() {
        let defaults = UserDefaults.standard
        background = defaults.string(forKey: Keys.background).flatMap { RadialBackground(rawValue: $0) } ?? .disc
        buttonStyle = defaults.string(forKey: Keys.buttonStyle).flatMap { RadialButtonStyle(rawValue: $0) } ?? .monochrome
        let scale = defaults.object(forKey: Keys.buttonScale) as? Double ?? 1
        buttonScale = min(max(scale, Self.buttonScaleRange.lowerBound), Self.buttonScaleRange.upperBound)
        showsCenter = defaults.object(forKey: Keys.showsCenter) as? Bool ?? true
        showsLabel = defaults.object(forKey: Keys.showsLabel) as? Bool ?? true
        showsWedge = defaults.object(forKey: Keys.showsWedge) as? Bool ?? true
    }

    func reset() {
        background = .disc
        buttonStyle = .monochrome
        buttonScale = 1
        showsCenter = true
        showsLabel = true
        showsWedge = true
    }
}
