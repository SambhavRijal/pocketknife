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
    /// The panel shown while open; nil = pick from what's live.
    var selectedPanel: ExpandedPanel?
    /// Set by swiping or tapping a bubble: this activity stays in the main spot.
    private(set) var pinnedID: String?
    /// How close the pointer is to the island on each display, 0 (far) to 1 (touching), in steps.
    var pull: [CGDirectDisplayID: Double] = [:]
    /// Panels that are being typed into keep the island open when the pointer leaves.
    var holdOpen = 0
    /// The display shown files are being dragged over.
    var dropTargetDisplay: CGDirectDisplayID?

    @ObservationIgnored private var expiry: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let settings = IslandSettings.shared

    private init() {}

    // MARK: - Publishing

    /// Adds or replaces an activity. Ignored when its kind is switched off.
    func show(_ activity: IslandActivity, seconds: Double? = nil) {
        guard settings.isOn(activity.kind) else { return }
        let options = settings.options(activity.kind)
        var activity = activity
        let existing = activities[activity.id]
        if let existing, !activity.isTransient { activity.started = existing.started }
        activities[activity.id] = activity

        if activity.isTransient {
            expiry[activity.id]?.cancel()
            let id = activity.id
            let duration = seconds ?? options.seconds
            expiry[id] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }
                self?.end(id: id)
            }
        }

        if existing == nil, options.display != .silent, activity.isTransient || activity.isCritical {
            react(CompanionMood.for(activity))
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
        expiry[id]?.cancel()
        expiry[id] = nil
        activities[id] = nil
        if pinnedID == id { pinnedID = nil }
    }

    func end(kind: ActivityKind) {
        for id in activities.values.filter({ $0.kind == kind }).map(\.id) { end(id: id) }
    }

    func removeAll() {
        for task in expiry.values { task.cancel() }
        expiry = [:]
        activities = [:]
        pinnedID = nil
        state = .collapsed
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
            .filter { settings.isOn($0.kind) }
            .sorted { a, b in
                if a.isCritical != b.isCritical { return a.isCritical }
                if a.isTransient != b.isTransient { return a.isTransient }
                if a.isTransient { return a.started > b.started }
                let (ra, rb) = (rank(a), rank(b))
                if ra != rb { return ra < rb }
                return a.started > b.started
            }
    }

    /// What fills both sides of the notch.
    var primary: IslandActivity? {
        let candidates = ordered.filter { display($0) == .compact }
        if let urgent = candidates.first(where: { $0.isCritical || $0.isTransient }) { return urgent }
        if let pinnedID, let pinned = candidates.first(where: { $0.id == pinnedID }) { return pinned }
        return candidates.first
    }

    /// Up to two small bubbles beside the island.
    var bubbles: [IslandActivity] {
        let mainID = primary?.id
        return Array(ordered.filter {
            $0.id != mainID && (display($0) == .compact || display($0) == .bubble)
        }.prefix(2))
    }

    /// Everything that can be listed when the island is open.
    var listed: [IslandActivity] {
        ordered.filter { display($0) != .silent }
    }

    /// Swipes the main spot to the next (1) or previous (-1) activity.
    func cyclePrimary(_ step: Int) {
        let candidates = ordered.filter { display($0) == .compact && !$0.isTransient }
        guard candidates.count > 1 else { return }
        let current = candidates.firstIndex { $0.id == primary?.id } ?? 0
        let next = (current + step + candidates.count) % candidates.count
        pinnedID = candidates[next].id
    }

    func pin(_ id: String) {
        pinnedID = id
    }

    // MARK: - Companion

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

    func expand(on display: CGDirectDisplayID? = nil, panel: ExpandedPanel? = nil) {
        guard let target = display ?? IslandController.shared.defaultDisplayID else { return }
        if let panel { selectedPanel = panel }
        guard state != .expanded(target) else { return }
        state = .expanded(target)
        if settings.config.hapticOnOpen {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        IslandController.shared.didExpand()
    }

    func collapse() {
        guard state != .collapsed else { return }
        state = .collapsed
        selectedPanel = nil
        IslandController.shared.didCollapse()
    }

    func toggleExpanded(on display: CGDirectDisplayID? = nil) {
        if isExpanded { collapse() } else { expand(on: display) }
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
