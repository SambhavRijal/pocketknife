import AppKit
import Observation
import SwiftUI

/// Holds the live activities, decides which one the island shows, and whether it's open.
///
/// Like iOS: a critical activity always wins; a short alert (HUD, device connected) briefly
/// takes the main spot; otherwise the user's priority order decides. Up to two others show as
/// bubbles beside the island.
@Observable
@MainActor
final class IslandCenter {
    static let shared = IslandCenter()

    enum State: Equatable {
        case collapsed
        case expanded(CGDirectDisplayID)
    }

    private(set) var activities: [String: IslandActivity] = [:]
    private(set) var state: State = .collapsed
    /// The display the pointer is resting on the island of (a small "peek" grow).
    var peekDisplay: CGDirectDisplayID?
    /// The panel picked or asked for since the island opened; nil = the one it opened on.
    var selectedPanel: ExpandedPanel?
    /// Set by swiping or tapping a bubble: this activity stays in the main spot.
    private(set) var pinnedID: String?
    /// How close the pointer is to the island on each display, 0 (far) to 1 (touching), in steps.
    var pull: [CGDirectDisplayID: Double] = [:]
    /// Panels that are being typed into keep the island open when the pointer leaves.
    var holdOpen = 0
    /// The display shown files are being dragged over.
    var dropTargetDisplay: CGDirectDisplayID?

    /// The panel decided on when the island opened, so it never changes under the pointer.
    private var openedPanel: ExpandedPanel?
    /// Whether the person is really using the open island: they picked a tab, clicked inside it or
    /// opened it with the keyboard. Resting the pointer on it, or a tab the system opened, doesn't
    /// count. Only then may a panel take the keyboard, hold the island open or start the camera.
    private(set) var isEngaged = false
    private var openAlertID: String?
    /// Activities shown although their kind is off, because the person asked for them.
    private var askedFor: Set<String> = []

    @ObservationIgnored private var expiry: [String: Task<Void, Never>] = [:]
    /// When each short alert runs out, and what's left of it while the countdown is on hold.
    @ObservationIgnored private var expiresAt: [String: Date] = [:]
    @ObservationIgnored private var onHold: [String: Double] = [:]
    @ObservationIgnored private var isHolding = false
    @ObservationIgnored private var hoveredDisplays: Set<CGDirectDisplayID> = []
    @ObservationIgnored private let settings = IslandSettings.shared

    private init() {}

    // MARK: - Publishing

    /// Adds or replaces an activity. Ignored when its kind is switched off, unless it answers
    /// something the person just did (`evenIfOff`): a button must always have a visible result.
    func show(_ activity: IslandActivity, seconds: Double? = nil, evenIfOff: Bool = false) {
        guard settings.isOn(activity.kind) || (evenIfOff && settings.config.enabled) else { return }
        if evenIfOff { askedFor.insert(activity.id) } else { askedFor.remove(activity.id) }
        let options = settings.options(activity.kind)
        var activity = activity
        let existing = activities[activity.id]
        if let existing, !activity.isTransient { activity.started = existing.started }
        activities[activity.id] = activity

        // Whatever it replaces may have been counting down.
        cancelExpiry(activity.id)
        if activity.isTransient { expire(activity.id, after: seconds ?? options.seconds) }

        if existing == nil { IslandController.shared.islandWillGrow() }
        if existing == nil || (activity.isCritical && existing?.isCritical == false),
           options.display != .silent, let mood = Self.messengerMood(for: activity) {
            react(mood, for: 3)
        }

        if existing == nil, options.display != .silent {
            if options.sound { NSSound(named: "Pop")?.play() }
            if options.haptic { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }
        }
    }

    /// Changes an activity in place, if it's still live.
    func update(id: String, _ change: (inout IslandActivity) -> Void) {
        guard var activity = activities[id] else { return }
        change(&activity)
        activities[id] = activity
    }

    func end(id: String) {
        cancelExpiry(id)
        activities[id] = nil
        askedFor.remove(id)
        if pinnedID == id { pinnedID = nil }
    }

    func end(kind: ActivityKind) {
        for id in activities.values.filter({ $0.kind == kind }).map(\.id) { end(id: id) }
    }

    func removeAll() {
        for task in expiry.values { task.cancel() }
        expiry = [:]
        expiresAt = [:]
        onHold = [:]
        activities = [:]
        askedFor = []
        pinnedID = nil
        hoveredDisplays = []
        collapse()
        updateHold()
    }

    // MARK: - Countdowns

    private func expire(_ id: String, after seconds: Double) {
        guard !isHolding else {
            onHold[id] = seconds
            return
        }
        expiresAt[id] = Date().addingTimeInterval(seconds)
        expiry[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.end(id: id)
        }
    }

    private func cancelExpiry(_ id: String) {
        expiry[id]?.cancel()
        expiry[id] = nil
        expiresAt[id] = nil
        onHold[id] = nil
    }

    /// The pointer came onto or left the island on one display.
    func setHovering(_ inside: Bool, on display: CGDirectDisplayID) {
        if inside { hoveredDisplays.insert(display) } else { hoveredDisplays.remove(display) }
        updateHold()
    }

    /// Short alerts wait while the pointer is on the island or it's open, and stay at least two
    /// more seconds after that, so there's time to reach their buttons.
    private func updateHold() {
        let hold = isExpanded || !hoveredDisplays.isEmpty
        guard hold != isHolding else { return }
        isHolding = hold
        if hold {
            for (id, date) in expiresAt {
                expiry[id]?.cancel()
                onHold[id] = max(0, date.timeIntervalSinceNow)
            }
            expiry = [:]
            expiresAt = [:]
        } else {
            let waiting = onHold
            onHold = [:]
            for (id, left) in waiting where activities[id] != nil { expire(id, after: max(2, left)) }
        }
    }

    // MARK: - Choosing

    private func rank(_ activity: IslandActivity) -> Int {
        settings.config.fullPriority.firstIndex(of: activity.kind) ?? 99
    }

    private func display(_ activity: IslandActivity) -> ActivityDisplay {
        settings.options(activity.kind).display
    }

    /// Everything live and switched on, most important first.
    var ordered: [IslandActivity] {
        activities.values
            .filter { settings.isOn($0.kind) || (askedFor.contains($0.id) && settings.config.enabled) }
            .sorted { a, b in
                if a.isCritical != b.isCritical { return a.isCritical }
                if a.isTransient != b.isTransient { return a.isTransient }
                if a.isTransient { return a.started > b.started }
                let (ra, rb) = (rank(a), rank(b))
                if ra != rb { return ra < rb }
                return a.started > b.started
            }
    }

    /// The dots already say it, so camera and microphone don't take the main spot as well.
    private func isShownAsDot(_ activity: IslandActivity) -> Bool {
        settings.config.privacyDots && !activity.isTransient
            && (activity.kind == .camera || activity.kind == .microphone)
    }

    /// What fills both sides of the notch.
    var primary: IslandActivity? {
        let candidates = ordered.filter { display($0) == .compact && !isShownAsDot($0) }
        if let urgent = candidates.first(where: { $0.isCritical || $0.isTransient }) { return urgent }
        if let pinnedID, let pinned = candidates.first(where: { $0.id == pinnedID }) { return pinned }
        return candidates.first
    }

    /// Up to two small bubbles beside the island.
    var bubbles: [IslandActivity] {
        let mainID = primary?.id
        return Array(ordered.filter {
            $0.id != mainID && $0.id != "shelf.added" && !($0.kind == .shelf && primary?.kind == .shelf) && !isShownAsDot($0) && (display($0) == .compact || display($0) == .bubble)
        }.prefix(2))
    }

    /// Everything that can be listed when the island is open.
    var listed: [IslandActivity] {
        // "On the shelf" is only the closed island's notice; the shelf's own row has the total.
        ordered.filter { display($0) != .silent && $0.id != "shelf.added" }
    }

    /// Swipes the main spot to the next (1) or previous (-1) activity.
    func cyclePrimary(_ step: Int) {
        let candidates = ordered.filter { display($0) == .compact && !$0.isTransient && !isShownAsDot($0) }
        guard candidates.count > 1 else { return }
        let current = candidates.firstIndex { $0.id == primary?.id } ?? 0
        let next = (current + step + candidates.count) % candidates.count
        pinnedID = candidates[next].id
    }

    // MARK: - Companion

    /// The companion is a messenger: it only comes out when something you waited for is done, a
    /// meeting has started, or a question is waiting.
    static func messengerMood(for activity: IslandActivity) -> CompanionMood? {
        switch activity.kind {
        case .timer where activity.isCritical: .cheer
        case .agents where activity.isTransient: .cheer
        case .agents where activity.isCritical, .inbox where activity.isCritical: .alert
        case .calendar where activity.isCritical: .alert
        default: nil
        }
    }

    /// What the companion is reacting to right now; nil = it's tucked away.
    private(set) var companionMood: CompanionMood?
    @ObservationIgnored private var companionTask: Task<Void, Never>?

    func react(_ mood: CompanionMood, for seconds: Double = 3.2) {
        guard settings.config.companion else { return }
        companionMood = mood
        companionTask?.cancel()
        companionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.companionMood = nil
        }
    }

    // MARK: - Open and close

    var isExpanded: Bool { state != .collapsed }

    func isExpanded(on display: CGDirectDisplayID) -> Bool {
        state == .expanded(display)
    }

    /// Opens the island. `panel` shows that tab for now, without replacing the remembered one.
    /// `engaged` is for the keyboard shortcuts: the person is using it from the start.
    func expand(on display: CGDirectDisplayID? = nil, panel: ExpandedPanel? = nil, engaged: Bool = false) {
        guard let target = display ?? IslandController.shared.defaultDisplayID else { return }
        if let panel { selectedPanel = panel }
        if engaged { isEngaged = true }
        guard state != .expanded(target) else { return }
        if !isExpanded {
            openedPanel = preferredPanel(in: availablePanels)
            if let primary, !primary.actions.isEmpty, primary.isTransient { openAlertID = primary.id }
        }
        state = .expanded(target)
        updateHold()
        if settings.config.hapticOnOpen {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        IslandController.shared.didExpand()
    }

    func collapse() {
        guard state != .collapsed else { return }
        state = .collapsed
        selectedPanel = nil
        openedPanel = nil
        isEngaged = false
        openAlertID = nil
        updateHold()
        IslandController.shared.didCollapse()
    }

    func toggleExpanded(on display: CGDirectDisplayID? = nil, engaged: Bool = false) {
        if isExpanded { collapse() } else { expand(on: display, engaged: engaged) }
    }

    // MARK: - Panels

    /// The person picked a tab: show it, and open on it next time.
    func choosePanel(_ panel: ExpandedPanel) {
        selectedPanel = panel
        engage()
        if settings.config.rememberTab, settings.config.lastPanel != panel { settings.config.lastPanel = panel }
    }

    /// The person clicked inside the open island: from now on a panel may take the keyboard.
    func engage() {
        if isExpanded, !isEngaged { isEngaged = true }
    }

    /// The panels that can be shown right now, in the person's order.
    var availablePanels: [ExpandedPanel] {
        let panels = settings.config.visiblePanels.filter { panel in
            switch panel {
            case .nowPlaying: settings.isOn(.nowPlaying) && NowPlayingSource.shared.track != nil
            case .timers: settings.isOn(.timer)
            case .shelf: settings.isOn(.shelf)
            case .calendar: settings.isOn(.calendar) // without permission it offers to allow it
            case .activities, .claude, .notes, .mirror, .menuBar: true
            case .watch: settings.isOn(.watch)
            case .agents: settings.isOn(.agents)
            }
        }
        // A waiting question always has a tab that shows it, even when both are hidden.
        if !AskSource.shared.pending.isEmpty, !panels.contains(.activities), !panels.contains(.agents) {
            return [.activities] + panels
        }
        return panels.isEmpty ? [.activities] : panels
    }

    /// The panel to show: the one picked or asked for, else the one decided on when it opened. If
    /// that isn't available right now another stands in, and it returns once it's back.
    func currentPanel(in panels: [ExpandedPanel]) -> ExpandedPanel {
        if let selectedPanel, panels.contains(selectedPanel) { return selectedPanel }
        if let openedPanel, panels.contains(openedPanel) { return openedPanel }
        return preferredPanel(in: panels)
    }

    /// A waiting question's tab, else the remembered tab, else the one chosen in Settings, else the one matching what's live.
    private func preferredPanel(in panels: [ExpandedPanel]) -> ExpandedPanel {
        let config = settings.config
        if !AskSource.shared.pending.isEmpty,
           let asking = [ExpandedPanel.activities, .agents].first(where: panels.contains) { return asking }
        if config.rememberTab, let last = config.lastPanel, panels.contains(last) { return last }
        if let preferred = config.defaultPanel, panels.contains(preferred) { return preferred }
        if let live = primary.map({ Self.panel(for: $0.kind) }), panels.contains(live) { return live }
        return panels.first ?? .activities
    }

    /// The tab that is about this kind of activity.
    static func panel(for kind: ActivityKind) -> ExpandedPanel {
        switch kind {
        case .nowPlaying: .nowPlaying
        case .timer: .timers
        case .shelf: .shelf
        case .calendar: .calendar
        case .watch: .watch
        case .agents: .agents
        default: .activities
        }
    }

    /// Opens the island on the tab about this activity.
    func open(_ activity: IslandActivity, on display: CGDirectDisplayID) {
        let wanted = Self.panel(for: activity.kind)
        expand(on: display, panel: availablePanels.contains(wanted) ? wanted : .activities, engaged: true)
    }

    /// The short alert with buttons that was showing when the island opened. The open island shows
    /// it above the panel, whatever tab is remembered. nil once it's gone.
    var openAlert: IslandActivity? {
        guard let openAlertID, let alert = activities[openAlertID], !alert.actions.isEmpty else { return nil }
        return alert
    }

    /// Dismisses what the island shows: closes it if open, otherwise ends the main short alert.
    func dismissCurrent() {
        if isExpanded {
            collapse()
        } else if let primary, primary.isTransient || primary.kind == .lowBattery {
            end(id: primary.id)
        }
    }
}
