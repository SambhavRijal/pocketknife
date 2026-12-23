import AppKit
import CoreGraphics
import IOKit
import Observation
import SwiftUI
import PocketknifeKit

// Scroll Reverser: per-device scroll direction, like the Scroll Reverser app.
//
// A session event tap sees every scroll event. Each one is traced back to the mouse or
// trackpad that sent it (the event's HID sender ID, looked up in the I/O Registry), so every
// device gets its own row: direction, horizontal direction, a fixed step size for wheels,
// and the stats Scroll Reverser shows. Events posted by other apps are left alone.
// Needs Accessibility, like the radial menu's mouse button.
//
// The same tap can also reverse the trackpad swipe between desktops (Spaces) and full-screen
// apps. That swipe isn't a scroll event: it reaches the Dock as a private "dock control" event
// (CGS type 30, HID type 23). Flipping its progress and velocity makes the desktop follow
// the fingers the other way while the swipe stays interactive. The field numbers are
// undocumented; they come from open-source tools (iss, InstantSpaceSwitcher) and may change
// with a macOS update.

/// Which way content moves when you scroll.
enum ReverserDirection: String, CaseIterable, Identifiable, Codable {
    /// Content follows your fingers (macOS's default).
    case natural
    /// Content moves the other way, like Windows or older Macs.
    case classic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .natural: "Natural"
        case .classic: "Classic"
        }
    }
}

/// Horizontal scrolling for a device.
enum ReverserHorizontal: String, CaseIterable, Identifiable, Codable {
    case matchVertical, natural, classic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .matchVertical: "Match vertical"
        case .natural: "Natural"
        case .classic: "Classic"
        }
    }
}

enum ReverserDeviceKind: String, Codable {
    case mouse, trackpad

    var title: String {
        switch self {
        case .mouse: "Mouse"
        case .trackpad: "Trackpad"
        }
    }

    var symbol: String {
        switch self {
        case .mouse: "computermouse"
        case .trackpad: "rectangle.and.hand.point.up.left"
        }
    }
}

/// One mouse or trackpad and its settings.
struct ScrollDevice: Codable, Identifiable, Equatable {
    /// "device|USB|12538|5184#discrete": transport, vendor ID, product ID, scrolling type.
    let id: String
    var name: String
    var reportedName: String
    var kind: ReverserDeviceKind
    var isContinuous: Bool
    var direction: ReverserDirection
    var horizontal: ReverserHorizontal = .matchVertical
    /// Every wheel click scrolls exactly `stepSize` lines (no acceleration). Wheels only.
    var stepEnabled = false
    var stepSize = 3
    var firstSeen: Date

    /// The custom name, or what the device reports when that's empty.
    var displayName: String { name.isEmpty ? reportedName : name }
}

/// Usage numbers for a device, updated as it scrolls.
struct ScrollDeviceStats: Codable {
    var lastUsed: Date?
    var points: Double = 0
    /// What macOS itself does for this device's events (its Natural scrolling setting).
    var systemNatural: Bool?
}

@Observable
@MainActor
final class ScrollReverser {
    static let shared = ScrollReverser()
    static let stepRange = 1...10

    private enum Keys {
        static let enabled = "scrollReverser.enabled"
        static let devices = "scrollReverser.devices"
        static let stats = "scrollReverser.stats"
        static let reverseSpaceSwipes = "scrollReverser.reverseSpaceSwipes"
    }

    var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Keys.enabled); apply() }
    }

    /// Reverse the three- or four-finger swipe between desktops and full-screen apps.
    /// Independent of the per-device scroll settings.
    var reversesSpaceSwipes: Bool {
        didSet { UserDefaults.standard.set(reversesSpaceSwipes, forKey: Keys.reverseSpaceSwipes); apply() }
    }

    /// Something needs the event tap.
    private var wantsTap: Bool { isEnabled || reversesSpaceSwipes }

    /// Every device seen so far, in the order they first scrolled.
    private(set) var devices: [ScrollDevice]
    /// The event tap is installed and working.
    private(set) var isRunning = false
    /// Turned on, but macOS refused the event tap (no Accessibility access yet).
    private(set) var needsAccessibility = false
    /// Goes up (at most once a second) when stats change, so open panels refresh.
    private(set) var statsVersion = 0

    @ObservationIgnored private var stats: [String: ScrollDeviceStats]
    @ObservationIgnored private var statsDirty = false
    @ObservationIgnored private var ticksSinceSave = 0
    @ObservationIgnored private var indexByID: [String: Int] = [:]
    @ObservationIgnored private var identityBySender: [UInt64: DeviceIdentity] = [:]
    @ObservationIgnored private var timer: Timer?

    private init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.bool(forKey: Keys.enabled)
        reversesSpaceSwipes = defaults.bool(forKey: Keys.reverseSpaceSwipes)
        devices = defaults.data(forKey: Keys.devices)
            .flatMap { try? JSONDecoder().decode([ScrollDevice].self, from: $0) } ?? []
        stats = defaults.data(forKey: Keys.stats)
            .flatMap { try? JSONDecoder().decode([String: ScrollDeviceStats].self, from: $0) } ?? [:]
        rebuildIndex()
    }

    // MARK: Public

    /// Call once at launch.
    func start() {
        apply()
    }

    /// Tries again to install the tap, e.g. once Accessibility has been granted.
    func retryIfNeeded() {
        if wantsTap && !isRunning { apply() }
    }

    func device(_ id: String) -> ScrollDevice? {
        indexByID[id].map { devices[$0] }
    }

    func stats(for id: String) -> ScrollDeviceStats {
        _ = statsVersion
        return stats[id] ?? ScrollDeviceStats()
    }

    func update(_ device: ScrollDevice) {
        guard let index = indexByID[device.id] else { return }
        var device = device
        device.stepSize = min(max(device.stepSize, Self.stepRange.lowerBound), Self.stepRange.upperBound)
        devices[index] = device
        saveDevices()
    }

    /// Removes a device from the list; it comes back (with default settings) when it next scrolls.
    func forget(_ id: String) {
        devices.removeAll { $0.id == id }
        stats[id] = nil
        rebuildIndex()
        saveDevices()
        saveStats()
    }

    // MARK: Tap

    private func apply() {
        ScrollEventTap.reverseSpaceSwipes = reversesSpaceSwipes
        if wantsTap {
            isRunning = ScrollEventTap.install()
            needsAccessibility = !isRunning
        } else {
            ScrollEventTap.remove()
            isRunning = false
            needsAccessibility = false
        }
        if !isRunning {
            timer?.invalidate()
            timer = nil
            if statsDirty { publishStats() }
        }
    }

    /// Scrolling marks the stats dirty; one timer a second later publishes them (and saves now and
    /// then). Nothing is scheduled while nobody scrolls, so an idle Mac never wakes for this.
    private func scheduleStatsPublish() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: false) { _ in
            MainActor.assumeIsolated { ScrollReverser.shared.publishStats() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func publishStats() {
        timer = nil
        guard statsDirty else { return }
        statsDirty = false
        statsVersion &+= 1
        ticksSinceSave += 1
        if ticksSinceSave >= 15 || !isRunning { saveStats() }
    }

    /// Called by the tap (on the main run loop) for every hardware scroll event.
    fileprivate func handle(_ event: CGEvent) {
        guard isEnabled else { return } // the tap may be on only for the desktop swipe
        guard let identity = identity(for: event) else { return } // posted by an app: leave it
        let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let id = identity.base + (continuous ? "#continuous" : "#discrete")
        // True when macOS has already flipped this event for Natural scrolling.
        let inverted = NSEvent(cgEvent: event)?.isDirectionInvertedFromDevice ?? true

        let device: ScrollDevice
        if let index = indexByID[id] {
            device = devices[index]
        } else {
            // New devices start out doing what macOS already does, so nothing changes until asked.
            device = ScrollDevice(id: id, name: identity.name, reportedName: identity.name,
                                  kind: identity.isTrackpad ? .trackpad : .mouse,
                                  isContinuous: continuous,
                                  direction: inverted ? .natural : .classic,
                                  firstSeen: Date())
            devices.append(device)
            indexByID[id] = devices.count - 1
            saveDevices()
        }

        var entry = stats[id] ?? ScrollDeviceStats()
        entry.lastUsed = Date()
        entry.points += abs(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1))
            + abs(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2))
        entry.systemNatural = inverted
        stats[id] = entry
        if !statsDirty {
            statsDirty = true
            scheduleStatsPublish()
        }

        Self.transform(event, for: device, continuous: continuous, inverted: inverted)
    }

    private static func transform(_ event: CGEvent, for device: ScrollDevice, continuous: Bool, inverted: Bool) {
        if !continuous && device.stepEnabled {
            applyStep(device.stepSize, to: event,
                      delta: .scrollWheelEventDeltaAxis1, fixed: .scrollWheelEventFixedPtDeltaAxis1,
                      point: .scrollWheelEventPointDeltaAxis1)
            applyStep(device.stepSize, to: event,
                      delta: .scrollWheelEventDeltaAxis2, fixed: .scrollWheelEventFixedPtDeltaAxis2,
                      point: .scrollWheelEventPointDeltaAxis2)
        }
        let wantsNatural = device.direction == .natural
        if wantsNatural != inverted {
            flip(event, delta: .scrollWheelEventDeltaAxis1, fixed: .scrollWheelEventFixedPtDeltaAxis1,
                 point: .scrollWheelEventPointDeltaAxis1)
        }
        let wantsNaturalSideways = switch device.horizontal {
        case .matchVertical: wantsNatural
        case .natural: true
        case .classic: false
        }
        if wantsNaturalSideways != inverted {
            flip(event, delta: .scrollWheelEventDeltaAxis2, fixed: .scrollWheelEventFixedPtDeltaAxis2,
                 point: .scrollWheelEventPointDeltaAxis2)
        }
    }

    private static func flip(_ event: CGEvent, delta: CGEventField, fixed: CGEventField, point: CGEventField) {
        let d = event.getIntegerValueField(delta)
        let f = event.getDoubleValueField(fixed)
        let p = event.getIntegerValueField(point)
        event.setIntegerValueField(delta, value: -d)
        event.setDoubleValueField(fixed, value: -f)
        event.setIntegerValueField(point, value: -p)
    }

    private static func applyStep(_ step: Int, to event: CGEvent, delta: CGEventField, fixed: CGEventField, point: CGEventField) {
        let d = event.getIntegerValueField(delta)
        guard d != 0 else { return }
        let p = event.getIntegerValueField(point)
        // Pixels per line as macOS worked it out for this event, so pixel-based apps match.
        let pixelsPerLine = p != 0 ? abs(Double(p) / Double(d)) : 10
        let lines = Int64(d > 0 ? step : -step)
        event.setIntegerValueField(delta, value: lines)
        event.setDoubleValueField(fixed, value: Double(lines))
        event.setIntegerValueField(point, value: Int64((Double(lines) * pixelsPerLine).rounded()))
    }

    // MARK: Devices

    private func identity(for event: CGEvent) -> DeviceIdentity? {
        let sender = HIDSender.senderID(of: event)
        if sender != 0 {
            if let known = identityBySender[sender] { return known }
            let found = HIDSender.identity(forSender: sender)
            identityBySender[sender] = found
            return found
        }
        // No hardware sender: synthesized by an app (remote desktop, mouse utilities…).
        if event.getIntegerValueField(.eventSourceUnixProcessID) != 0 { return nil }
        return .unknown
    }

    private func rebuildIndex() {
        indexByID = Dictionary(uniqueKeysWithValues: devices.enumerated().map { ($1.id, $0) })
    }

    private func saveDevices() {
        if let data = try? JSONEncoder().encode(devices) {
            UserDefaults.standard.set(data, forKey: Keys.devices)
        }
    }

    private func saveStats() {
        ticksSinceSave = 0
        if let data = try? JSONEncoder().encode(stats) {
            UserDefaults.standard.set(data, forKey: Keys.stats)
        }
    }
}

/// What a scroll event's sender is, from the I/O Registry.
struct DeviceIdentity {
    /// "device|<transport>|<vendor ID>|<product ID>"
    let base: String
    let name: String
    let isTrackpad: Bool

    static let unknown = DeviceIdentity(base: "device|unknown|0|0", name: "Unknown device", isTrackpad: false)
}

/// Finds the HID device behind a scroll event: `CGEventCopyIOHIDEvent` and
/// `IOHIDEventGetSenderID` (exported but private, as WebKit and Scroll Reverser use them),
/// then the service with that registry ID.
enum HIDSender {
    private typealias CopyHIDEvent = @convention(c) (OpaquePointer) -> OpaquePointer?
    private typealias GetSenderID = @convention(c) (OpaquePointer) -> UInt64

    private static let copyHIDEvent: CopyHIDEvent? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventCopyIOHIDEvent") else { return nil }
        return unsafeBitCast(symbol, to: CopyHIDEvent.self)
    }()

    private static let getSenderID: GetSenderID? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOHIDEventGetSenderID") else { return nil }
        return unsafeBitCast(symbol, to: GetSenderID.self)
    }()

    static func senderID(of event: CGEvent) -> UInt64 {
        guard let copyHIDEvent, let getSenderID else { return 0 }
        let cgEvent = OpaquePointer(Unmanaged.passUnretained(event).toOpaque())
        guard let hidEvent = copyHIDEvent(cgEvent) else { return 0 }
        defer { Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(hidEvent)).release() }
        return getSenderID(hidEvent)
    }

    static func identity(forSender sender: UInt64) -> DeviceIdentity {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(sender))
        guard service != 0 else { return .unknown }
        defer { IOObjectRelease(service) }

        func value(_ key: String) -> Any? {
            IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString, kCFAllocatorDefault,
                                            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
        }

        let name = (value("Product") as? String) ?? "Unknown device"
        let transport = (value("Transport") as? String) ?? "unknown"
        let vendor = (value("VendorID") as? NSNumber)?.intValue ?? 0
        let product = (value("ProductID") as? NSNumber)?.intValue ?? 0
        return DeviceIdentity(base: "device|\(transport)|\(vendor)|\(product)",
                              name: name,
                              isTrackpad: name.localizedCaseInsensitiveContains("trackpad"))
    }
}

/// The event tap itself. macOS calls it from C on the main run loop.
enum ScrollEventTap {
    nonisolated(unsafe) private static var tap: CFMachPort?
    nonisolated(unsafe) private static var runLoopSource: CFRunLoopSource?
    /// Set from the main actor; read in the callback (also on the main run loop).
    nonisolated(unsafe) static var reverseSpaceSwipes = false

    /// Private event fields of the Dock's swipe gesture (see the note at the top of the file).
    private static let cgsTypeField = CGEventField(rawValue: 55)!      // real event type
    private static let hidTypeField = CGEventField(rawValue: 110)!     // IOHIDEventType
    private static let swipeMotionField = CGEventField(rawValue: 123)! // horizontal or vertical
    private static let swipeProgressField = CGEventField(rawValue: 124)! // cumulative distance
    private static let swipeVelocityXField = CGEventField(rawValue: 129)!
    private static let dockControlType: Int64 = 30
    private static let hidDockSwipe: Int64 = 23
    private static let horizontalMotion: Int64 = 1

    /// Installs the tap if it isn't already. False when macOS refuses (no Accessibility).
    static func install() -> Bool {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: true)
            return true
        }
        // Scroll events, plus the Dock's swipe events (type 30, raw value only: not in CGEventType).
        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue) | CGEventMask(1 << dockControlType)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: nil
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        runLoopSource = source
        return true
    }

    static func remove() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        runLoopSource = nil
    }

    private static let callback: CGEventTapCallBack = { _, type, event, _ in
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = ScrollEventTap.tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if type == .scrollWheel {
            // The tap's run loop source is on the main run loop.
            MainActor.assumeIsolated {
                ScrollReverser.shared.handle(event)
            }
        } else if type.rawValue == UInt32(dockControlType), reverseSpaceSwipes {
            reverseDockSwipe(event)
        }
        return Unmanaged.passUnretained(event)
    }

    /// Flips a real horizontal desktop swipe, so the desktop moves the other way.
    private static func reverseDockSwipe(_ event: CGEvent) {
        guard event.getIntegerValueField(cgsTypeField) == dockControlType,
              event.getIntegerValueField(hidTypeField) == hidDockSwipe,
              event.getIntegerValueField(swipeMotionField) == horizontalMotion,
              // Only the trackpad's own events; swipes posted by apps are left alone.
              event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return }
        event.setDoubleValueField(swipeProgressField, value: -event.getDoubleValueField(swipeProgressField))
        event.setDoubleValueField(swipeVelocityXField, value: -event.getDoubleValueField(swipeVelocityXField))
    }
}

// MARK: - Panel

/// Scroll Reverser's panel, in the same card style as the Display and Audio tabs: an on/off
/// switch, then a row per mouse or trackpad with its direction chips, a wheel's fixed step,
/// and details that fold open. Shown from the Toggles tab and in Settings ▸ Scroll Reverser.
struct ScrollReverserPanel: View {
    @Bindable private var reverser = ScrollReverser.shared
    private let permissions = Permissions.shared
    @State private var expanded: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PKCard {
                PKCardSection("Devices", accessory: { enableToggle }) {
                    if reverser.needsAccessibility {
                        accessibilityNote
                    }
                    if reverser.devices.isEmpty {
                        Label(reverser.isEnabled
                              ? "Scroll with each mouse and trackpad to add it here."
                              : "Turn it on, then scroll with each mouse and trackpad to add it here.",
                              systemImage: "hand.draw")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(reverser.devices) { device in
                    PKDivider()
                    PKCardSection {
                        ScrollDeviceRow(device: device, isExpanded: expanded == device.id) {
                            withAnimation(PKMotion.shift) {
                                expanded = expanded == device.id ? nil : device.id
                            }
                        }
                    }
                }
            }
            .opacity(reverser.isEnabled ? 1 : 0.6)

            PKCard {
                PKCardSection("Gestures") {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "rectangle.split.3x1.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.indigo)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Reverse swipe between desktops")
                                .font(.system(size: 12, weight: .medium))
                            Text("Flips the three- or four-finger trackpad swipe that moves between desktops and full-screen apps.")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 6)
                        Toggle("Reverse swipe between desktops", isOn: $reverser.reversesSpaceSwipes)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                    }
                    Label("Experimental: it uses an undocumented macOS gesture, so a macOS update could stop it working.",
                          systemImage: "flask")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .pkAccent()
        .task {
            // Accessibility doesn't notify on change, so poll while visible and retry the tap.
            while !Task.isCancelled {
                permissions.refresh()
                reverser.retryIfNeeded()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var enableToggle: some View {
        Toggle("On", isOn: $reverser.isEnabled)
            .toggleStyle(.switch)
            .controlSize(.mini)
            .font(.system(size: 11))
            .help("Turn Scroll Reverser on or off")
    }

    private var accessibilityNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text("Pocketknife needs Accessibility access to change scrolling. It starts as soon as it's allowed.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)

            Button(permissions.status(.accessibility) == .notDetermined ? "Grant Accessibility…" : "Open Privacy Settings") {
                Task { await permissions.request(.accessibility) }
            }
            .buttonStyle(ChipButtonStyle(isSelected: false))
        }
    }
}

/// One mouse or trackpad: icon, name, what it is and when it last scrolled, its direction
/// badge; Natural / Classic chips; a wheel's fixed step; and a fold with its details.
private struct ScrollDeviceRow: View {
    let device: ScrollDevice
    let isExpanded: Bool
    let onToggleDetails: () -> Void
    private let reverser = ScrollReverser.shared

    var body: some View {
        let stats = reverser.stats(for: device.id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: device.kind == .trackpad ? "rectangle.and.hand.point.up.left.fill" : "computermouse.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(device.kind == .trackpad ? Color.teal : Color.orange)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(device.displayName)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(detail(stats))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                PKBadge(text: device.direction.title, color: device.direction == .natural ? .blue : .purple)
                Button(action: onToggleDetails) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .foregroundStyle(isExpanded ? Color.accentColor : Color.secondary)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.primary.opacity(isExpanded ? 0.1 : 0.06)))
                        .contentShape(Circle())
                }
                .buttonStyle(PKPressStyle())
                .help(isExpanded ? "Hide details" : "Details")
            }

            HStack(spacing: 6) {
                ForEach(ReverserDirection.allCases) { direction in
                    Button {
                        set(\.direction, direction)
                    } label: {
                        Label(direction.title, systemImage: direction == .natural ? "hand.point.up.left" : "scroll")
                    }
                    .buttonStyle(ChipButtonStyle(isSelected: device.direction == direction))
                }
            }

            if !device.isContinuous {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                    Text("Fixed step")
                        .font(.system(size: 11.5))
                    Spacer(minLength: 6)
                    Text(device.stepEnabled ? "\(device.stepSize) line\(device.stepSize == 1 ? "" : "s")" : "Off")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(device.stepEnabled ? Color.primary : Color.secondary)
                    Stepper("Step size", value: binding(\.stepSize), in: ScrollReverser.stepRange)
                        .labelsHidden()
                        .controlSize(.mini)
                        .disabled(!device.stepEnabled)
                    Toggle("Fixed step", isOn: binding(\.stepEnabled))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
                .help("Each wheel click scrolls the same number of lines, without acceleration")
            }

            if isExpanded {
                details(stats)
                    .transition(PKMotion.unfoldTransition)
            }
        }
    }

    private func details(_ stats: ScrollDeviceStats) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(device.reportedName, text: Binding(
                get: { reverser.device(device.id)?.name ?? device.name },
                set: { set(\.name, $0) } // empty falls back to the reported name
            ))
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .help("Rename this device")

            VStack(alignment: .leading, spacing: 5) {
                Text("Sideways scrolling")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(ReverserHorizontal.allCases) { option in
                        Button(option == .matchVertical ? "Same" : option.title) {
                            set(\.horizontal, option)
                        }
                        .buttonStyle(ChipButtonStyle(isSelected: device.horizontal == option))
                        .help(option.title)
                    }
                }
            }

            HStack(spacing: 6) {
                PKMiniStat(symbol: "arrow.up.and.down", title: "Scrolled",
                           value: Int(stats.points.rounded()).formatted(.number.notation(.compactName)))
                PKMiniStat(symbol: "calendar", title: "First seen",
                           value: device.firstSeen.formatted(.dateTime.day().month(.abbreviated)))
                PKMiniStat(symbol: "apple.logo", title: "macOS",
                           value: stats.systemNatural.map { $0 ? "Natural" : "Classic" } ?? "–")
            }

            VStack(spacing: 4) {
                PKDetailRow(title: "Kind", value: "\(device.kind.title) · \(device.isContinuous ? "continuous" : "wheel")")
                PKDetailRow(title: "Reported name", value: device.reportedName)
                PKDetailRow(title: "Identifier", value: device.id)
            }

            Button("Forget Device") {
                reverser.forget(device.id)
            }
            .buttonStyle(ChipButtonStyle(isSelected: false, isDestructive: true))
            .help("Remove it from the list. It comes back with default settings when it next scrolls.")
        }
        .padding(.top, 2)
    }

    private func detail(_ stats: ScrollDeviceStats) -> String {
        let type = device.isContinuous ? (device.kind == .trackpad ? "Trackpad" : "Smooth scrolling") : "Scroll wheel"
        guard let last = stats.lastUsed else { return type }
        if Date().timeIntervalSince(last) < 30 { return "\(type) · scrolling now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return "\(type) · \(formatter.localizedString(for: last, relativeTo: Date()))"
    }

    private func set<Value>(_ keyPath: WritableKeyPath<ScrollDevice, Value>, _ value: Value) {
        var updated = reverser.device(device.id) ?? device
        updated[keyPath: keyPath] = value
        reverser.update(updated)
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<ScrollDevice, Value>) -> Binding<Value> {
        Binding(
            get: { (reverser.device(device.id) ?? device)[keyPath: keyPath] },
            set: { set(keyPath, $0) }
        )
    }
}
