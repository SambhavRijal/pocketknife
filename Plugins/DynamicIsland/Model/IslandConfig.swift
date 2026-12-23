import SwiftUI

// MARK: - Activities

/// Everything the island can show. The raw value is stored in settings, so never rename one.
enum ActivityKind: String, CaseIterable, Codable, Identifiable {
    case nowPlaying, volumeHUD, brightnessHUD, charging, lowBattery, bluetooth, timer
    case microphone, camera, calendar, shelf, download, notification, runaway, inbox
    case clipboard, screenshot, watch, agents

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nowPlaying: "Now Playing"
        case .volumeHUD: "Volume"
        case .brightnessHUD: "Brightness"
        case .charging: "Charging"
        case .lowBattery: "Low Battery"
        case .bluetooth: "AirPods & Bluetooth"
        case .timer: "Timers & Pomodoro"
        case .microphone: "Microphone in Use"
        case .camera: "Camera in Use"
        case .calendar: "Next Meeting"
        case .shelf: "File Shelf"
        case .download: "Downloads"
        case .notification: "Notifications (beta)"
        case .runaway: "Runaway App Alert"
        case .inbox: "Scripts, Shortcuts & AI Agents"
        case .clipboard: "Smart Clipboard"
        case .screenshot: "Screenshots"
        case .watch: "Watch Anything"
        case .agents: "AI Agents"
        }
    }

    var summary: String {
        switch self {
        case .nowPlaying: "Artwork, waveform and controls for what's playing."
        case .volumeHUD: "An island-style volume display when the volume changes."
        case .brightnessHUD: "An island-style brightness display, external monitors included. Needs Accessibility."
        case .charging: "A short charge animation when you plug in."
        case .lowBattery: "Stays in the island when the battery runs low, until you plug in."
        case .bluetooth: "Devices sliding in when they connect, with their battery."
        case .timer: "Countdowns, a stopwatch and Pomodoro, right in the island."
        case .microphone: "A dot while any app is using the microphone."
        case .camera: "A dot while any app is using the camera."
        case .calendar: "A heads-up before meetings, with a Join button."
        case .shelf: "Drop files on the island to keep them for later or AirDrop them."
        case .download: "Downloads in progress and when they finish."
        case .notification: "Mirrors notification banners in the island. Needs Accessibility."
        case .runaway: "Flags an app that keeps a CPU core busy for minutes, with Quit."
        case .inbox: "Messages from scripts, Shortcuts and coding agents like Claude Code."
        case .clipboard: "Reacts to what you copy: colour swatches and formats, sums answered, links, Explain and Fix for text, Copy Text from images."
        case .screenshot: "Every screenshot pops up with Copy Text, Ask Claude and Shelf."
        case .watch: "Turn any part of any window into a live activity, with an alert when it changes, finishes or shows a word. Needs Screen Recording."
        case .agents: "Claude Code and Codex sessions: who's working, what finished, and today's tokens."
        }
    }

    var symbol: String {
        switch self {
        case .nowPlaying: "music.note"
        case .volumeHUD: "speaker.wave.2.fill"
        case .brightnessHUD: "sun.max.fill"
        case .charging: "bolt.fill"
        case .lowBattery: "battery.25percent"
        case .bluetooth: "airpodspro"
        case .timer: "timer"
        case .microphone: "mic.fill"
        case .camera: "video.fill"
        case .calendar: "calendar"
        case .shelf: "tray.full.fill"
        case .download: "arrow.down.circle.fill"
        case .notification: "bell.badge.fill"
        case .runaway: "flame.fill"
        case .inbox: "sparkles"
        case .clipboard: "doc.on.clipboard.fill"
        case .screenshot: "camera.viewfinder"
        case .watch: "eye.circle.fill"
        case .agents: "sparkle"
        }
    }

    var color: Color {
        switch self {
        case .nowPlaying: .pink
        case .volumeHUD, .brightnessHUD: .gray
        case .charging, .lowBattery: .green
        case .bluetooth: .blue
        case .timer: .orange
        case .microphone: .orange
        case .camera: .green
        case .calendar: .red
        case .shelf, .download: .blue
        case .notification: .red
        case .runaway: .red
        case .inbox: .purple
        case .clipboard: .teal
        case .screenshot: .white
        case .watch: .orange
        case .agents: Color(red: 0.85, green: 0.47, blue: 0.34)
        }
    }

    /// Short alerts that go away on their own.
    var isTransient: Bool {
        switch self {
        case .volumeHUD, .brightnessHUD, .charging, .bluetooth, .notification, .inbox, .clipboard, .screenshot: true
        default: false
        }
    }

    var defaultSeconds: Double {
        switch self {
        case .volumeHUD, .brightnessHUD: 1.5
        case .notification, .inbox: 5
        case .clipboard: 4
        case .screenshot: 8
        default: 3
        }
    }

    var defaultDisplay: ActivityDisplay {
        switch self {
        case .shelf, .watch: .bubble
        default: .compact
        }
    }

    /// Kinds whose source needs a system permission, for the settings rows.
    var permissionNote: String? {
        switch self {
        case .brightnessHUD: "Accessibility"
        case .notification: "Accessibility"
        case .bluetooth: "Bluetooth"
        case .calendar: "Calendars"
        case .download: "Downloads folder"
        default: nil
        }
    }
}

/// How an activity is allowed to appear.
enum ActivityDisplay: String, Codable, CaseIterable, Identifiable {
    /// Both sides of the notch.
    case compact
    /// A small bubble beside the island.
    case bubble
    /// Only in the list when you open the island.
    case openOnly
    /// Kept, but never shown.
    case silent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: "Around the notch"
        case .bubble: "Bubble only"
        case .openOnly: "Only when I open it"
        case .silent: "Silent"
        }
    }
}

struct KindOptions: Codable, Equatable {
    var isOn: Bool
    var display: ActivityDisplay
    /// How long a short alert stays (transient kinds only).
    var seconds: Double
    var sound: Bool
    var haptic: Bool = false

    fileprivate enum CodingKeys: String, CodingKey {
        case isOn, display, seconds, sound, haptic
    }
}

// MARK: - Look and behaviour

enum IslandStyle: String, Codable, CaseIterable, Identifiable {
    case notch, pill, off
    /// For Macs with Apple's own Dynamic Island: draw nothing at the top, but keep the shelf,
    /// HUDs and timers in a drop-down under it.
    case standAside

    var id: String { rawValue }
    var title: String {
        switch self {
        case .notch: "Around the notch"
        case .pill: "Floating pill"
        case .off: "Off"
        case .standAside: "Drop-down only (Apple's island)"
        }
    }
}

enum ExpandedWidth: String, Codable, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var points: CGFloat {
        switch self {
        case .small: 420
        case .medium: 500
        case .large: 580
        }
    }
}

enum MotionStyle: String, Codable, CaseIterable, Identifiable {
    case smooth, apple, snappy, reduced, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .smooth: "Smooth"
        case .apple: "Springy (like iPhone)"
        case .snappy: "Snappy"
        case .reduced: "Reduced (fades only)"
        case .none: "None"
        }
    }
}

enum RestAccessory: String, Codable, CaseIterable, Identifiable {
    case none, battery, clock
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "Nothing (looks like the notch)"
        case .battery: "Battery"
        case .clock: "Clock"
        }
    }
}

enum OpenTrigger: String, Codable, CaseIterable, Identifiable {
    case hover, click, shortcut
    var id: String { rawValue }
    var title: String {
        switch self {
        case .hover: "Hover"
        case .click: "Click"
        case .shortcut: "Shortcut only"
        }
    }
}

enum DisplayChoice: String, Codable, CaseIterable, Identifiable {
    case builtIn, all, active
    var id: String { rawValue }
    var title: String {
        switch self {
        case .builtIn: "Built-in display (or main display when the lid is closed)"
        case .all: "All displays"
        case .active: "The display you're working on"
        }
    }
}

enum FullScreenRule: String, Codable, CaseIterable, Identifiable {
    case hide, importantOnly, always
    var id: String { rawValue }
    var title: String {
        switch self {
        case .hide: "Always hide"
        case .importantOnly: "Only important things"
        case .always: "Always show"
        }
    }
}

enum ExpandedPanel: String, Codable, CaseIterable, Identifiable {
    case nowPlaying, timers, shelf, calendar, activities, claude, notes, mirror, watch, agents, menuBar
    var id: String { rawValue }
    var title: String {
        switch self {
        case .nowPlaying: "Now Playing"
        case .timers: "Timers"
        case .shelf: "Shelf"
        case .calendar: "Calendar"
        case .activities: "Activities"
        case .claude: "Ask Claude"
        case .notes: "Notes"
        case .mirror: "Mirror"
        case .watch: "Watch"
        case .agents: "AI Agents"
        case .menuBar: "Behind the Notch"
        }
    }
    var symbol: String {
        switch self {
        case .nowPlaying: "music.note"
        case .timers: "timer"
        case .shelf: "tray.full"
        case .calendar: "calendar"
        case .activities: "list.bullet"
        case .claude: "sparkle"
        case .notes: "note.text"
        case .mirror: "person.crop.square"
        case .watch: "eye"
        case .agents: "cpu"
        case .menuBar: "menubar.rectangle"
        }
    }
}

enum WaveformStyle: String, Codable, CaseIterable, Identifiable {
    case off, white, tinted
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "Off"
        case .white: "White"
        case .tinted: "Album colour"
        }
    }
}

/// How the music panel shows the artwork.
enum NowPlayingLook: String, Codable, CaseIterable, Identifiable {
    case disc, cover
    var id: String { rawValue }
    var title: String {
        switch self {
        case .disc: "Spinning record"
        case .cover: "Album cover"
        }
    }
}

enum IslandPreset: String, CaseIterable, Identifiable {
    case minimal, balanced, everything, custom
    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    /// Kinds switched on by this preset.
    var kinds: Set<ActivityKind> {
        switch self {
        case .minimal: [.nowPlaying, .volumeHUD, .charging, .lowBattery, .timer, .clipboard, .screenshot, .watch, .agents]
        case .balanced: [.nowPlaying, .volumeHUD, .charging, .lowBattery, .timer,
                         .bluetooth, .microphone, .camera, .calendar, .shelf, .download, .clipboard, .screenshot,
                         .watch, .agents]
        case .everything: Set(ActivityKind.allCases)
        case .custom: []
        }
    }
}

// MARK: - Per-feature options

struct NowPlayingOptions: Codable, Equatable {
    var look: NowPlayingLook = .disc
    var showArtwork = true
    var waveform: WaveformStyle = .tinted
    var scrubber = true
    var skipButtons = false
    var lyrics = false
    var outputPicker = true
    /// 0 = never hide.
    var hideAfterPausedMinutes: Double = 5
    /// Bundle ids to ignore (e.g. a browser).
    var ignoredApps: [String] = []

    fileprivate enum CodingKeys: String, CodingKey {
        case look, showArtwork, waveform, scrubber, skipButtons, lyrics, outputPicker, hideAfterPausedMinutes, ignoredApps
    }
}

struct HUDOptions: Codable, Equatable {
    /// Swallow the volume and brightness keys so only the island's HUD shows. Needs Accessibility.
    var replaceSystemHUD = false
    /// Number of steps from silent to full.
    var steps: Double = 16
    var brightnessOnExternal = true

    fileprivate enum CodingKeys: String, CodingKey {
        case replaceSystemHUD, steps, brightnessOnExternal
    }
}

struct BatteryOptions: Codable, Equatable {
    var chargingAnimation = true
    var showWattsAndTime = true
    var lowThreshold: Double = 15

    fileprivate enum CodingKeys: String, CodingKey {
        case chargingAnimation, showWattsAndTime, lowThreshold
    }
}

struct BluetoothOptions: Codable, Equatable {
    /// Empty = every device.
    var allowedDevices: [String] = []
    var showEachBud = true

    fileprivate enum CodingKeys: String, CodingKey {
        case allowedDevices, showEachBud
    }
}

struct TimerOptions: Codable, Equatable {
    var presets: [Int] = [1, 3, 5, 10, 15, 25]
    var pomodoroWork: Double = 25
    var pomodoroBreak: Double = 5
    var endSound = true

    fileprivate enum CodingKeys: String, CodingKey {
        case presets, pomodoroWork, pomodoroBreak, endSound
    }
}

struct NotificationOptions: Codable, Equatable {
    /// App names to mirror; empty = all.
    var allowedApps: [String] = []
    var showText = true

    fileprivate enum CodingKeys: String, CodingKey {
        case allowedApps, showText
    }
}

struct CalendarOptions: Codable, Equatable {
    var leadMinutes: Double = 5
    var onlyWithLinks = false
    var excludedCalendars: [String] = []
    /// How many days after today the calendar panel lists.
    var daysAhead: Double = 3

    fileprivate enum CodingKeys: String, CodingKey {
        case leadMinutes, onlyWithLinks, excludedCalendars, daysAhead
    }
}

struct ShelfOptions: Codable, Equatable {
    /// 0 = until Pocketknife quits.
    var keepHours: Double = 0
    var maxItems: Double = 12
    var airDrop = true

    fileprivate enum CodingKeys: String, CodingKey {
        case keepHours, maxItems, airDrop
    }
}

struct DownloadOptions: Codable, Equatable {
    var folders: [String] = ["~/Downloads"]

    fileprivate enum CodingKeys: String, CodingKey {
        case folders
    }
}

struct RunawayOptions: Codable, Equatable {
    var cpuPercent: Double = 90
    var minutes: Double = 5
    var ignoredApps: [String] = []

    fileprivate enum CodingKeys: String, CodingKey {
        case cpuPercent, minutes, ignoredApps
    }
}

struct InboxOptions: Codable, Equatable {
    var autoExpand = false
    /// Answer Claude Code's questions and permission requests in the island. Off until asked for.
    var askInIsland: Bool = false

    fileprivate enum CodingKeys: String, CodingKey {
        case autoExpand, askInIsland
    }
}

// MARK: - The whole configuration

struct IslandConfig: Codable, Equatable {
    var enabled = true
    var kinds: [String: KindOptions] = [:]
    var priority: [ActivityKind] = [.lowBattery, .calendar, .timer, .nowPlaying, .inbox, .notification,
                                    .runaway, .download, .microphone, .camera, .bluetooth, .charging,
                                    .shelf, .volumeHUD, .brightnessHUD]

    // Look
    var builtInStyle: IslandStyle = .notch
    var externalStyle: IslandStyle = .pill
    /// Kept only so older saved settings still decode; `openWidth` is what's used.
    var expandedWidth: ExpandedWidth = .medium
    /// Width of the open island, in points.
    var openWidth: Double = 460
    /// Minimum height of the open island; 0 = fit the content.
    var openMinHeight: Double = 0
    /// Size of the floating pill and its bubbles (1 = default).
    var pillSize: Double = 1
    /// Extra width added to the floating pill, in points.
    var pillExtraWidth: Double = 0
    /// Keep a small pill on displays without a notch even when nothing is live, so there's
    /// always something to hover or click.
    var pillAtRest = true
    /// Size of the notch drawn on displays that don't have a hardware one.
    var smallNotchWidth: Double = 160
    var smallNotchHeight: Double = 28
    var textScale: Double = 1
    /// The island swells as the pointer approaches.
    var magnetic = true
    /// Timers and downloads draw their progress around the island's outline.
    var outlineProgress = true
    /// Now Playing's bars move with the real sound (uses Screen Recording to hear it).
    var musicReactiveBars = false
    /// A little character beside the island that reacts to what happens.
    var companion = true
    var glow = false
    var motion: MotionStyle = .smooth
    var shadow = true
    var rest: RestAccessory = .none
    /// Stay inside the free part of the menu bar, so app menus and icons are never covered.
    var avoidMenuBarIcons: Bool = true
    /// Green and orange dots on every island while a camera or microphone is in use.
    var privacyDots: Bool = true

    // Behaviour
    var openTrigger: OpenTrigger = .hover
    var hoverDelay: Double = 0.3
    var closeDelay: Double = 0.4
    var clickOutsideCloses = true
    var swipeToDismiss = true
    var swipeToSwitch = true
    var hapticOnOpen = true
    var displays: DisplayChoice = .all
    var fullScreen: FullScreenRule = .importantOnly
    var hideFromCapture = true

    // Layout
    var panelOrder: [ExpandedPanel] = ExpandedPanel.allCases
    var hiddenPanels: [ExpandedPanel] = [.notes, .mirror]
    /// nil = open on the panel that matches what's live.
    var defaultPanel: ExpandedPanel?
    /// Open on the tab that was used last.
    var rememberTab: Bool = true
    var lastPanel: ExpandedPanel?

    // Features
    var nowPlaying = NowPlayingOptions()
    var hud = HUDOptions()
    var battery = BatteryOptions()
    var bluetooth = BluetoothOptions()
    var timer = TimerOptions()
    var notifications = NotificationOptions()
    var calendar = CalendarOptions()
    var shelf = ShelfOptions()
    var downloads = DownloadOptions()
    var runaway = RunawayOptions()
    var inbox = InboxOptions()
    /// Announce plain text, files and links as well when they're copied.
    var announceEveryCopy: Bool = false

    init() {}

    static func preset(_ preset: IslandPreset) -> IslandConfig {
        var config = IslandConfig()
        config.applyKinds(of: preset)
        return config
    }

    mutating func applyKinds(of preset: IslandPreset) {
        for kind in ActivityKind.allCases {
            var options = self[kind]
            options.isOn = preset.kinds.contains(kind)
            self[kind] = options
        }
        if preset == .everything { nowPlaying.lyrics = true }
    }

    subscript(kind: ActivityKind) -> KindOptions {
        get {
            kinds[kind.rawValue] ?? KindOptions(isOn: IslandPreset.minimal.kinds.contains(kind),
                                                display: kind.defaultDisplay,
                                                seconds: kind.defaultSeconds, sound: false)
        }
        set { kinds[kind.rawValue] = newValue }
    }

    /// Priority with any kind added in a later version appended.
    var fullPriority: [ActivityKind] {
        priority + ActivityKind.allCases.filter { !priority.contains($0) }
    }

    var visiblePanels: [ExpandedPanel] {
        (panelOrder + ExpandedPanel.allCases.filter { !panelOrder.contains($0) })
            .filter { !hiddenPanels.contains($0) }
    }

    var matchingPreset: IslandPreset {
        let on = Set(ActivityKind.allCases.filter { self[$0].isOn })
        return [IslandPreset.minimal, .balanced, .everything].first { $0.kinds == on } ?? .custom
    }

    // Tolerant decoding: a field missing or unreadable (say, from an older version) keeps its
    // default instead of throwing the whole configuration away.
    private enum CodingKeys: String, CodingKey {
        case enabled, kinds, priority, builtInStyle, externalStyle, expandedWidth, textScale, glow, motion
        case openWidth, openMinHeight, pillSize, pillExtraWidth, pillAtRest, smallNotchWidth, smallNotchHeight
        case shadow, rest, openTrigger, hoverDelay, closeDelay, clickOutsideCloses, swipeToDismiss
        case swipeToSwitch, hapticOnOpen, displays, fullScreen, hideFromCapture, panelOrder, hiddenPanels
        case defaultPanel, nowPlaying, hud, battery, bluetooth, timer, notifications, calendar, shelf
        case downloads, runaway, inbox, magnetic, outlineProgress, musicReactiveBars, companion
        case rememberTab, lastPanel, avoidMenuBarIcons, privacyDots, announceEveryCopy
    }

    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) {
            if let decoded = try? c.decodeIfPresent(T.self, forKey: key) { value = decoded }
        }
        read(.enabled, &enabled); read(.kinds, &kinds); read(.priority, &priority)
        read(.builtInStyle, &builtInStyle); read(.externalStyle, &externalStyle)
        read(.expandedWidth, &expandedWidth); read(.textScale, &textScale); read(.glow, &glow)
        // Older settings: carry the old preset over.
        if c.contains(.expandedWidth) { openWidth = Double(expandedWidth.points) }
        read(.openWidth, &openWidth); read(.openMinHeight, &openMinHeight)
        read(.pillSize, &pillSize); read(.pillExtraWidth, &pillExtraWidth); read(.pillAtRest, &pillAtRest)
        read(.smallNotchWidth, &smallNotchWidth); read(.smallNotchHeight, &smallNotchHeight)
        read(.motion, &motion); read(.shadow, &shadow); read(.rest, &rest)
        read(.openTrigger, &openTrigger); read(.hoverDelay, &hoverDelay); read(.closeDelay, &closeDelay)
        read(.clickOutsideCloses, &clickOutsideCloses); read(.swipeToDismiss, &swipeToDismiss)
        read(.swipeToSwitch, &swipeToSwitch); read(.hapticOnOpen, &hapticOnOpen)
        read(.displays, &displays); read(.fullScreen, &fullScreen); read(.hideFromCapture, &hideFromCapture)
        read(.panelOrder, &panelOrder); read(.hiddenPanels, &hiddenPanels)
        if let panel = try? c.decodeIfPresent(ExpandedPanel.self, forKey: .defaultPanel) { defaultPanel = panel }
        read(.nowPlaying, &nowPlaying); read(.hud, &hud); read(.battery, &battery)
        read(.bluetooth, &bluetooth); read(.timer, &timer); read(.notifications, &notifications)
        read(.calendar, &calendar); read(.shelf, &shelf); read(.downloads, &downloads)
        read(.runaway, &runaway); read(.inbox, &inbox)
        read(.magnetic, &magnetic); read(.outlineProgress, &outlineProgress)
        read(.musicReactiveBars, &musicReactiveBars); read(.companion, &companion)
        read(.rememberTab, &rememberTab); read(.avoidMenuBarIcons, &avoidMenuBarIcons)
        read(.privacyDots, &privacyDots); read(.announceEveryCopy, &announceEveryCopy)
        if let panel = try? c.decodeIfPresent(ExpandedPanel.self, forKey: .lastPanel) { lastPanel = panel }
        limitNumbers()
    }

    /// Keeps every number in a range the island can work with, e.g. after importing an edited file.
    private mutating func limitNumbers() {
        func limit(_ value: inout Double, _ range: ClosedRange<Double>) {
            value = value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : range.lowerBound
        }
        limit(&openWidth, 360...700); limit(&openMinHeight, 0...360)
        limit(&pillSize, 0.7...1.8); limit(&pillExtraWidth, 0...200)
        limit(&smallNotchWidth, 80...320); limit(&smallNotchHeight, 20...44)
        limit(&textScale, 0.85...1.4); limit(&hoverDelay, 0...1); limit(&closeDelay, 0...2)
        limit(&nowPlaying.hideAfterPausedMinutes, 0...30)
        limit(&hud.steps, 1...100); limit(&battery.lowThreshold, 1...50)
        limit(&timer.pomodoroWork, 1...180); limit(&timer.pomodoroBreak, 1...60)
        timer.presets = timer.presets.filter { (1...600).contains($0) }
        limit(&calendar.leadMinutes, 0...60); limit(&calendar.daysAhead, 1...7)
        limit(&shelf.keepHours, 0...720); limit(&shelf.maxItems, 1...50)
        limit(&runaway.cpuPercent, 10...1600); limit(&runaway.minutes, 1...60)
        for key in Array(kinds.keys) {
            guard var options = kinds[key] else { continue }
            limit(&options.seconds, 0.5...60)
            kinds[key] = options
        }
    }
}

// MARK: - Tolerant decoding of the parts

private extension KeyedDecodingContainer {
    /// Reads one field if it's there and readable; otherwise the default stays.
    func read<T: Decodable>(_ key: Key, into value: inout T) {
        if let decoded = try? decodeIfPresent(T.self, forKey: key) { value = decoded }
    }
}

extension KindOptions {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(isOn: try c.decode(Bool.self, forKey: .isOn), display: .compact, seconds: 3, sound: false)
        c.read(.display, into: &display)
        c.read(.seconds, into: &seconds)
        c.read(.sound, into: &sound)
        c.read(.haptic, into: &haptic)
    }
}

extension NowPlayingOptions {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.read(.look, into: &look)
        c.read(.showArtwork, into: &showArtwork)
        c.read(.waveform, into: &waveform)
        c.read(.scrubber, into: &scrubber)
        c.read(.skipButtons, into: &skipButtons)
        c.read(.lyrics, into: &lyrics)
        c.read(.outputPicker, into: &outputPicker)
        c.read(.hideAfterPausedMinutes, into: &hideAfterPausedMinutes)
        c.read(.ignoredApps, into: &ignoredApps)
    }
}

extension HUDOptions {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.read(.replaceSystemHUD, into: &replaceSystemHUD)
        c.read(.steps, into: &steps)
        c.read(.brightnessOnExternal, into: &brightnessOnExternal)
    }
}

extension BatteryOptions {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.read(.chargingAnimation, into: &chargingAnimation)
        c.read(.showWattsAndTime, into: &showWattsAndTime)
        c.read(.lowThreshold, into: &lowThreshold)
    }
}

extension BluetoothOptions {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.read(.allowedDevices, into: &allowedDevices)
        c.read(.showEachBud, into: &showEachBud)
    }
}

extension TimerOptions {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.read(.presets, into: &presets)
        c.read(.pomodoroWork, into: &pomodoroWork)
        c.read(.pomodoroBreak, into: &pomodoroBreak)
        c.read(.endSound, into: &endSound)
    }
}

extension NotificationOptions {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.read(.allowedApps, into: &allowedApps)
        c.read(.showText, into: &showText)
    }
}

extension CalendarOptions {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.read(.leadMinutes, into: &leadMinutes)
        c.read(.onlyWithLinks, into: &onlyWithLinks)
        c.read(.excludedCalendars, into: &excludedCalendars)
        c.read(.daysAhead, into: &daysAhead)
    }
}

extension ShelfOptions {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.read(.keepHours, into: &keepHours)
        c.read(.maxItems, into: &maxItems)
        c.read(.airDrop, into: &airDrop)
    }
}

extension DownloadOptions {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.read(.folders, into: &folders)
    }
}

extension RunawayOptions {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.read(.cpuPercent, into: &cpuPercent)
        c.read(.minutes, into: &minutes)
        c.read(.ignoredApps, into: &ignoredApps)
    }
}

extension InboxOptions {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.read(.autoExpand, into: &autoExpand)
        c.read(.askInIsland, into: &askInIsland)
    }
}
