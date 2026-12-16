import SwiftUI
import UniformTypeIdentifiers

/// The island on one display: collapsed (just the notch), compact (an activity on both sides),
/// a small peek while the pointer rests on it, and open.
struct IslandRootView: View {
    let display: IslandDisplayModel

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var openTask: Task<Void, Never>?
    @State private var closeTask: Task<Void, Never>?
    @State private var isHovering = false
    @State private var isDropTargeted = false

    private var center: IslandCenter { .shared }
    private var settings: IslandSettings { .shared }

    private struct AnimationKey: Equatable {
        var expanded: Bool
        var primaryID: String?
        var width: CGFloat
        var peek: Bool
        var bubbles: [String]
        var height: CGFloat
    }

    var body: some View {
        let config = settings.config
        let layout = Layout(display: display, config: config, center: center, isHovering: isHovering)

        ZStack(alignment: .top) {
            if layout.isVisible {
                island(layout, config)
                    .padding(.top, layout.topOffset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(animation(config, expanded: layout.expanded), value: AnimationKey(
            expanded: layout.expanded, primaryID: layout.primary?.id, width: layout.width,
            peek: layout.peek, bubbles: layout.bubbles.map(\.id), height: layout.height))
        .onDisappear {
            openTask?.cancel()
            closeTask?.cancel()
        }
    }

    // MARK: - The island

    @ViewBuilder
    private func island(_ layout: Layout, _ config: IslandConfig) -> some View {
        let shape = IslandShape(topRadius: layout.topRadius, bottomRadius: layout.bottomRadius, isPill: layout.isPill)

        content(layout, config)
            .frame(width: layout.width, height: layout.expanded ? nil : layout.height, alignment: .top)
            .frame(minHeight: layout.expanded ? layout.openMinHeight : nil, alignment: .top)
            .background(Color.black)
            .clipShape(shape)
            .contentShape(shape)
            .shadow(color: .black.opacity(layout.expanded && config.shadow ? 0.45 : 0), radius: 18, y: 8)
            .shadow(color: glowColor(layout, config), radius: 14)
            .overlay {
                // The island's own outline becomes the progress bar for timers and downloads.
                if !layout.expanded, config.outlineProgress, let primary = layout.primary,
                   let tint = Self.progressTint(primary.trailing) {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        shape
                            .trim(from: 0, to: Self.progress(of: primary, at: context.date))
                            .stroke(tint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                            .shadow(color: tint.opacity(0.8), radius: 4)
                            .animation(.linear(duration: 1), value: Self.progress(of: primary, at: context.date))
                    }
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                if !layout.expanded, !layout.bubbles.isEmpty {
                    bubbles(layout)
                        .fixedSize()
                        .offset(x: layout.width + 6 - (layout.isPill ? 0 : layout.topRadius))
                }
            }
            .overlay(alignment: .topLeading) {
                // The companion pops out on the left when something happens, or peeks when you come close.
                if !layout.expanded, config.companion, layout.isVisible,
                   let mood = center.companionMood ?? ((center.pull[display.displayID] ?? 0) >= 0.75 ? CompanionMood.idle : nil) {
                    let size = max(18, min(26, layout.height - 6))
                    CompanionView(mood: mood, size: size, anchor: CGPoint(
                        x: display.geometry.screenFrame.midX - layout.width / 2 - size,
                        y: display.geometry.screenFrame.maxY - layout.height / 2))
                        .offset(x: (layout.isPill ? 0 : layout.topRadius) - size - 8, y: (layout.height - size) / 2)
                        .allowsHitTesting(false)
                }
            }
            .onHover { hover($0, config: config, expanded: layout.expanded) }
            .onTapGesture {
                if !layout.expanded, config.openTrigger != .shortcut {
                    center.expand(on: display.displayID)
                }
            }
            .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted) { providers in
                guard settings.isOn(.shelf) else { return false }
                ShelfStore.shared.add(providers: providers)
                return true
            }
            .onChange(of: isDropTargeted) { _, targeted in
                if targeted, settings.isOn(.shelf) {
                    center.expand(on: display.displayID, panel: .shelf)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(layout.primary?.title ?? "Dynamic Island")
    }

    @ViewBuilder
    private func content(_ layout: Layout, _ config: IslandConfig) -> some View {
        if layout.expanded {
            IslandExpandedView(topInset: layout.isPill ? 6 : layout.barHeight, scale: layout.scale)
                .padding(.horizontal, layout.topRadius)
                // Content arrives once the shape is mostly open: it sharpens out of a blur and
                // drops into place from under the notch; it leaves fast so the shape can close.
                .transition(.asymmetric(
                    insertion: AnyTransition(.blurReplace)
                        .combined(with: .offset(x: 0, y: -10))
                        .combined(with: .scale(scale: 0.97, anchor: .top))
                        .animation(.spring(duration: 0.38, bounce: 0.1).delay(0.08)),
                    removal: AnyTransition.opacity
                        .combined(with: .scale(scale: 0.98, anchor: .top))
                        .animation(.easeIn(duration: 0.12))))
        } else if let primary = layout.primary {
            compactRow(primary, layout)
                .transition(AnyTransition(.blurReplace).animation(.smooth(duration: 0.28)))
        } else if layout.showsRest {
            restRow(layout, config)
        } else {
            Color.clear.frame(height: layout.height)
        }
    }

    private func compactRow(_ activity: IslandActivity, _ layout: Layout) -> some View {
        HStack(spacing: 0) {
            GlyphView(glyph: activity.leading, scale: layout.scale)
                .frame(width: layout.leadingWidth)
            if layout.isPill {
                Text(activity.title)
                    .font(.system(size: 11.5 * layout.scale, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity)
            } else {
                Spacer(minLength: layout.notchWidth + 8)
            }
            GlyphView(glyph: activity.trailing, scale: layout.scale)
                .frame(width: layout.trailingWidth)
        }
        .padding(.horizontal, Layout.sidePadding + layout.topRadius)
        .frame(height: layout.height)
        .id(activity.id)
    }

    @ViewBuilder
    private func restRow(_ layout: Layout, _ config: IslandConfig) -> some View {
        if layout.isPill {
            // The idle pill on a display without a notch: just the accessory, centred.
            restAccessory(layout, config)
                .frame(maxWidth: .infinity)
                .frame(height: layout.height)
        } else {
            HStack(spacing: 0) {
                Color.clear.frame(width: layout.leadingWidth)
                Spacer(minLength: layout.notchWidth + 8)
                restAccessory(layout, config)
                    .frame(width: layout.trailingWidth)
            }
            .padding(.horizontal, Layout.sidePadding + layout.topRadius)
            .frame(height: layout.height)
        }
    }

    @ViewBuilder
    private func restAccessory(_ layout: Layout, _ config: IslandConfig) -> some View {
        Group {
            switch config.rest {
            case .battery:
                if let state = PowerSource.shared.state {
                    GlyphView(glyph: .battery(state.fraction, state.isCharging), scale: layout.scale * 0.92)
                }
            case .clock:
                TimelineView(.everyMinute) { context in
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(.system(size: 12 * layout.scale, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
            case .none:
                EmptyView()
            }
        }
    }

    private func bubbles(_ layout: Layout) -> some View {
        HStack(spacing: 5) {
            ForEach(layout.bubbles) { bubble in
                Circle()
                    .fill(Color.black)
                    .frame(width: layout.height, height: layout.height)
                    .overlay(GlyphView(glyph: bubble.leading, scale: layout.scale * 0.85))
                    .contentShape(Circle())
                    .onTapGesture { center.pin(bubble.id) }
                    .help(bubble.title)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.top, layout.isPill ? 0 : 0)
    }

    // MARK: - Interaction

    private func hover(_ inside: Bool, config: IslandConfig, expanded: Bool) {
        isHovering = inside
        if inside {
            closeTask?.cancel()
            guard !expanded, config.openTrigger == .hover else { return }
            let delay = config.hoverDelay
            let id = display.displayID
            openTask?.cancel()
            openTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                IslandCenter.shared.expand(on: id)
            }
        } else {
            openTask?.cancel()
            guard expanded else { return }
            let delay = config.closeDelay
            closeTask?.cancel()
            closeTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, !isDropTargeted, IslandCenter.shared.holdOpen == 0 else { return }
                IslandCenter.shared.collapse()
            }
        }
    }

    private func animation(_ config: IslandConfig, expanded: Bool) -> Animation? {
        let motion = systemReduceMotion && config.motion != .none ? .reduced : config.motion
        switch motion {
        case .smooth:
            // Opening grows out of the notch with a small, capped swing; closing tucks back in
            // without any bounce and a little faster, so it never feels like it lingers.
            return expanded ? .spring(duration: 0.44, bounce: 0.16) : .spring(duration: 0.3, bounce: 0)
        case .apple: return .spring(response: 0.42, dampingFraction: expanded ? 0.78 : 0.9)
        case .snappy: return .spring(response: 0.26, dampingFraction: 0.92)
        case .reduced: return .easeInOut(duration: 0.18)
        case .none: return nil
        }
    }

    private static func progressTint(_ glyph: IslandGlyph) -> Color? {
        switch glyph {
        case .countdown(_, let color), .ring(_, let color): color
        default: nil
        }
    }

    /// 0…1 for a countdown (time used since it started) or a progress ring.
    private static func progress(of activity: IslandActivity, at now: Date) -> CGFloat {
        switch activity.trailing {
        case .ring(let fraction, _):
            return CGFloat(min(1, max(0, fraction)))
        case .countdown(let end, _):
            // A timer knows its full length; anything else counts from when it appeared.
            let total = TimerSource.shared.timers.first { $0.endDate == end }?.duration
                ?? end.timeIntervalSince(activity.started)
            guard total > 0 else { return 1 }
            return CGFloat(min(1, max(0, 1 - end.timeIntervalSince(now) / total)))
        default:
            return 0
        }
    }

    private func glowColor(_ layout: Layout, _ config: IslandConfig) -> Color {
        guard config.glow, layout.primary?.kind == .nowPlaying || layout.expanded,
              let tint = NowPlayingSource.shared.track?.tint else { return .clear }
        return tint.opacity(0.45)
    }
}

// MARK: - Layout

/// All the island's sizes for one moment, worked out in one place.
@MainActor
private struct Layout {
    static let sidePadding: CGFloat = 9

    let expanded: Bool
    let isPill: Bool
    let primary: IslandActivity?
    let bubbles: [IslandActivity]
    let scale: CGFloat
    let barHeight: CGFloat
    let notchWidth: CGFloat
    let height: CGFloat
    let width: CGFloat
    let topRadius: CGFloat
    let bottomRadius: CGFloat
    let topOffset: CGFloat
    let leadingWidth: CGFloat
    let trailingWidth: CGFloat
    let peek: Bool
    let showsRest: Bool
    let openMinHeight: CGFloat?
    let isVisible: Bool

    init(display: IslandDisplayModel, config: IslandConfig, center: IslandCenter, isHovering: Bool) {
        let geometry = display.geometry
        let standAside = display.style == .standAside
        expanded = center.isExpanded(on: display.displayID)
        // "Around the notch" on a screen without one draws a small notch of its own.
        isPill = display.style == .pill || standAside
        let fakeNotch = !isPill && !geometry.hasNotch
        let pillSize = isPill ? CGFloat(min(max(config.pillSize, 0.7), 1.8)) : 1
        scale = CGFloat(config.textScale) * (expanded ? 1 : pillSize)
        barHeight = fakeNotch ? CGFloat(min(max(config.smallNotchHeight, 20), 44)) : geometry.barHeight
        notchWidth = isPill ? 0 : (fakeNotch ? CGFloat(min(max(config.smallNotchWidth, 80), 320)) : geometry.notchWidth)

        // In full screen, the rule decides what may still show.
        var main = center.primary
        var others = center.bubbles
        if display.isFullScreen, !expanded {
            switch config.fullScreen {
            case .hide:
                main = nil; others = []
            case .importantOnly:
                if let current = main, !(current.isCritical || current.kind == .calendar || current.kind == .timer) {
                    main = nil
                }
                others = []
            case .always:
                break
            }
        }
        primary = main
        bubbles = others

        let base = isPill ? (max(26, geometry.barHeight - 4) * pillSize).rounded() : barHeight
        peek = isHovering && !expanded && config.openTrigger != .shortcut
        // Magnetic: the island swells a little as the pointer comes near, before you touch it.
        let pull = expanded || peek || !config.magnetic ? 0 : CGFloat(center.pull[display.displayID] ?? 0)
        height = base + (peek ? 3 : 0) + (4 * pull).rounded()
        let hasRest = config.rest != .none && !isPill
        // An idle pill on displays without a notch, so the island can be found and opened there.
        let pillIdle = isPill && !standAside && config.pillAtRest
            && !(display.isFullScreen && config.fullScreen != .always)
        showsRest = primary == nil && (hasRest || pillIdle)
        let extraWidth = isPill ? CGFloat(min(max(config.pillExtraWidth, 0), 200)) : 0
        let minH = CGFloat(min(max(config.openMinHeight, 0), 360))
        openMinHeight = minH > 0 ? minH : nil

        // At rest the island is exactly the hardware notch: no shoulders, the notch's own corners.
        let atRest = !expanded && primary == nil && !showsRest && !peek
        topRadius = isPill ? 0 : (expanded ? 14 : (atRest ? 0 : 6))
        bottomRadius = isPill ? (expanded ? 26 : base / 2) : (expanded ? 26 : (atRest ? 8 : 10))
        topOffset = standAside ? geometry.barHeight + 6 : (isPill ? max(0, (geometry.barHeight - base) / 2) : 0)
        if let primary {
            leadingWidth = primary.leading.preferredWidth * scale
            trailingWidth = primary.trailing.preferredWidth * scale
        } else if hasRest {
            leadingWidth = 52 * scale
            trailingWidth = 52 * scale
        } else if pillIdle {
            leadingWidth = 0
            trailingWidth = config.rest == .none ? 0 : 52 * scale
        } else {
            leadingWidth = 0
            trailingWidth = 0
        }

        let body: CGFloat
        if expanded {
            body = CGFloat(min(max(config.openWidth, 360), 700))
        } else if let primary {
            let middle = isPill ? min(170, max(60, CGFloat(primary.title.count) * 6.5 * scale)) + 16 : notchWidth + 8
            body = leadingWidth + trailingWidth + middle + 2 * Self.sidePadding + extraWidth
        } else if pillIdle {
            body = (config.rest == .none ? 64 * pillSize : trailingWidth + 24) + extraWidth
        } else if showsRest {
            body = notchWidth + 8 + leadingWidth + trailingWidth + 2 * Self.sidePadding
        } else {
            body = isPill ? 0 : notchWidth
        }
        width = (body + (peek ? 12 : 0) + 18 * pull + 2 * topRadius).rounded()

        // A pill (or the stand-aside drop-down) only exists while something is live.
        let pillHasSomething = expanded || primary != nil || showsRest
        isVisible = config.enabled && (isPill ? pillHasSomething : true)
            && !(display.isFullScreen && config.fullScreen == .hide && !expanded)
    }
}
