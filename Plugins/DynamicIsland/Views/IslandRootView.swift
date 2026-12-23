import SwiftUI
import UniformTypeIdentifiers

/// The island on one display: collapsed (just the notch), compact (an activity on both sides),
/// a small peek while the pointer rests on it, and open.
struct IslandRootView: View {
    let display: IslandDisplayModel

    @Environment(\.accessibilityDifferentiateWithoutColor) private var withoutColor
    @State private var openTask: Task<Void, Never>?
    @State private var closeTask: Task<Void, Never>?
    @State private var isOnBubble = false
    @State private var dotsTask: Task<Void, Never>?
    @State private var isDropTargeted = false

    private var center: IslandCenter { .shared }
    private var settings: IslandSettings { .shared }

    private struct AnimationKey: Equatable {
        var expanded: Bool
        var primaryID: String?
        var frame: CGRect
        var neck: CGRect
        var bubbles: [String]
    }

    var body: some View {
        let config = settings.config
        let layout = IslandLayout(display: display)

        ZStack(alignment: .topLeading) {
            if layout.isVisible {
                island(layout, config)
                    .offset(x: layout.originX, y: layout.topOffset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(layout.expanded ? IslandTheme.open : IslandTheme.close, value: AnimationKey(
            expanded: layout.expanded, primaryID: layout.primary?.id,
            frame: CGRect(x: layout.originX, y: layout.topOffset, width: layout.width, height: layout.height),
            neck: CGRect(x: layout.neckLeading, y: 0, width: layout.neckTrailing, height: layout.neckHeight),
            bubbles: layout.bubbles.map(\.id)))
        .onAppear { display.dots = currentDots }
        .onChange(of: currentDots) { _, dots in show(dots) }
        .onChange(of: layout.isVisible) { _, visible in
            // A view that goes away doesn't report that the pointer left it.
            if !visible { hover(false, config: config, expanded: false) }
        }
        .onDisappear {
            openTask?.cancel()
            closeTask?.cancel()
            dotsTask?.cancel()
        }
    }

    // MARK: - The island

    @ViewBuilder
    private func island(_ layout: IslandLayout, _ config: IslandConfig) -> some View {
        let shape = layout.shape

        content(layout, config)
            .frame(width: layout.width, height: layout.expanded ? nil : layout.height, alignment: .topLeading)
            .frame(minHeight: layout.expanded ? layout.openMinHeight : nil, alignment: .top)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { display.openHeight = $0 }
            .background(Color.black)
            .clipShape(shape)
            .background { shadow(shape, layout, config) }
            .contentShape(clickShape(layout))
            .overlay {
                // The island's own outline becomes the progress bar for timers and downloads.
                if !layout.expanded, config.outlineProgress, let primary = layout.primary,
                   let tint = Self.progressTint(primary.trailing) {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let progress = Self.progress(of: primary, at: context.date)
                        shape
                            .trim(from: 0, to: progress)
                            .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            // Near the start its round end would be a stray dot.
                            .opacity(progress < 0.03 ? 0 : 1)
                            .animation(IslandTheme.tick, value: progress)
                    }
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
            // The bubbles aren't part of the island: resting on one doesn't open it.
            .overlay(alignment: .topLeading) {
                if !layout.bubbles.isEmpty {
                    bubbles(layout)
                        .fixedSize()
                        .offset(x: layout.bubblesX)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(center.primary?.title ?? "Dynamic Island")
    }

    /// Shadow and glow, cut off at the bottom of the menu bar: even a faint pixel over an icon
    /// would take its clicks.
    private func shadow(_ shape: IslandShape, _ layout: IslandLayout, _ config: IslandConfig) -> some View {
        shape
            .fill(Color.black)
            .shadow(color: .black.opacity(layout.expanded && config.shadow ? 0.45 : 0), radius: 18, y: 8)
            .shadow(color: glowColor(layout, config), radius: 14)
            .mask {
                Rectangle()
                    .padding(.horizontal, -60)
                    .padding(.bottom, -60)
                    .padding(.top, layout.shadowTop ?? -60)
            }
            .allowsHitTesting(false)
    }

    private func clickShape(_ layout: IslandLayout) -> IslandShape {
        var shape = layout.shape
        shape.topSlop = layout.topSlop
        return shape
    }

    /// The row at menu bar height stays exactly as it was when the island opens; the body appears
    /// under it.
    private func content(_ layout: IslandLayout, _ config: IslandConfig) -> some View {
        ZStack(alignment: .topLeading) {
            if layout.expanded {
                IslandExpandedView(topInset: layout.topInset, scale: layout.scale, barWidth: layout.barWidth)
                    .padding(.horizontal, layout.topRadius)
                    .transition(IslandTheme.bodyTransition)
            }
            if layout.showsRow {
                Group {
                    if layout.isPill { pillRow(layout, config) } else { notchRow(layout, config) }
                }
                .frame(width: layout.rowWidth, height: layout.rowHeight, alignment: .leading)
                .offset(x: layout.rowX)
            }
        }
    }

    // MARK: - The row at menu bar height

    /// Two wings with the notch between them. Every width is explicit, so the gap stays exactly on
    /// the notch however different the wings are.
    private func notchRow(_ layout: IslandLayout, _ config: IslandConfig) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                leading(layout)
                    .padding(.leading, layout.leadingWidth > 0 ? IslandMath.outerPadding : 0)
                Spacer(minLength: 0)
                if layout.dotsOnLeft { dots(layout.dotWidth).transition(.opacity) }
            }
            .frame(width: layout.leftWing)
            Color.clear.frame(width: layout.notchWidth)
            HStack(spacing: 0) {
                if layout.dotsOnRight { dots(layout.dotWidth).transition(.opacity) }
                Spacer(minLength: 0)
                trailing(layout, config)
                    .padding(.trailing, layout.trailingWidth > 0 ? IslandMath.outerPadding : 0)
            }
            .frame(width: layout.rightWing)
        }
    }

    private func pillRow(_ layout: IslandLayout, _ config: IslandConfig) -> some View {
        HStack(spacing: 0) {
            leading(layout)
            if let primary = layout.primary, layout.titleWidth > 0 {
                Text(primary.title)
                    .font(.system(size: 12 * layout.scale, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity)
                    .id(primary.id)
                    .transition(IslandTheme.swapTransition)
            } else {
                Spacer(minLength: 0)
            }
            trailing(layout, config)
            // Without anything beside it, an accessory sits in the middle.
            if layout.primary == nil { Spacer(minLength: 0) }
        }
        .padding(.leading, IslandMath.outerPadding)
        .padding(.trailing, IslandMath.outerPadding + (layout.dotsOnRight ? IslandMath.dotSlot : 0))
        .overlay(alignment: .trailing) {
            // Centred 13 from the pill's end.
            if layout.dotsOnRight { dots(layout.dotWidth).padding(.trailing, 3.5).transition(.opacity) }
        }
    }

    @ViewBuilder
    private func leading(_ layout: IslandLayout) -> some View {
        if let primary = layout.primary, layout.leadingWidth > 0 {
            Group {
                if let mood = messenger(for: primary) {
                    CompanionView(mood: mood, size: 16, anchor: CGPoint(
                        x: display.windowMinX + layout.originX + layout.rowX + IslandMath.outerPadding
                            + layout.leadingWidth / 2,
                        y: display.geometry.screenFrame.maxY - layout.rowHeight / 2),
                                  // It moves for a moment, then a waiting question keeps it out but still.
                                  still: center.companionMood == nil)
                } else {
                    GlyphView(glyph: primary.leading, scale: layout.scale)
                }
            }
            .frame(width: layout.leadingWidth)
            .id(primary.id)
            .transition(IslandTheme.swapTransition)
        }
    }

    @ViewBuilder
    private func trailing(_ layout: IslandLayout, _ config: IslandConfig) -> some View {
        if layout.trailingWidth > 0 {
            if let primary = layout.primary {
                GlyphView(glyph: primary.trailing, scale: layout.scale, isShort: layout.trailingIsShort)
                    .frame(width: layout.trailingWidth)
                    .id(primary.id)
                    .transition(IslandTheme.swapTransition)
            } else if layout.showsRest {
                restAccessory(layout, config)
                    .frame(width: layout.trailingWidth)
            }
        }
    }

    @ViewBuilder
    private func restAccessory(_ layout: IslandLayout, _ config: IslandConfig) -> some View {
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

    /// The companion stands in for the left glyph of the activity it brings: something finished,
    /// a meeting started, or a question is waiting.
    private func messenger(for activity: IslandActivity) -> CompanionMood? {
        guard settings.config.companion, !display.isFullScreen else { return nil }
        if activity.isCritical, activity.kind == .agents || activity.kind == .inbox,
           !AskSource.shared.pending.isEmpty { return .asking }
        guard let mood = center.companionMood, IslandCenter.messengerMood(for: activity) == mood else { return nil }
        return mood
    }

    private func bubbles(_ layout: IslandLayout) -> some View {
        HStack(spacing: IslandMath.bubbleSpacing) {
            ForEach(layout.bubbles) { bubble in
                IslandBubble(activity: bubble, size: layout.bubbleSize, scale: layout.scale * 0.9) {
                    center.open(bubble, on: display.displayID)
                } onHover: { inside in
                    // The bubbles are outside the island, but resting on one doesn't close it.
                    isOnBubble = inside
                    if inside { closeTask?.cancel() } else { closeSoon() }
                }
                .transition(.scale.combined(with: .opacity))
            }
        }
    }

    // MARK: - Camera and microphone dots

    private var currentDots: PrivacyDotState {
        PrivacyDotState(camera: PrivacySource.shared.cameraInUse, microphone: PrivacySource.shared.micInUse)
    }

    /// New dots show at once; they go a second after the device stops, so they don't flicker.
    private func show(_ dots: PrivacyDotState) {
        dotsTask?.cancel()
        display.dots = PrivacyDotState(camera: display.dots.camera || dots.camera,
                                       microphone: display.dots.microphone || dots.microphone)
        guard display.dots != dots else { return }
        dotsTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            display.dots = dots
        }
    }

    /// Camera above microphone, always in the same place.
    private func dots(_ width: CGFloat) -> some View {
        VStack(spacing: withoutColor ? 2 : 4) {
            if display.dots.camera {
                dot(Color(red: 0.20, green: 0.84, blue: 0.29), symbol: "video.fill", label: "Camera in use")
            }
            if display.dots.microphone {
                dot(Color(red: 1, green: 0.62, blue: 0.04), symbol: "mic.fill", label: "Microphone in use")
            }
        }
        .frame(width: width)
    }

    private func dot(_ color: Color, symbol: String, label: String) -> some View {
        Group {
            if withoutColor {
                Image(systemName: symbol).font(.system(size: 9, weight: .semibold)).foregroundStyle(color)
            } else {
                Circle().fill(color).frame(width: 6, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    // MARK: - Interaction

    private func hover(_ inside: Bool, config: IslandConfig, expanded: Bool) {
        display.isHovering = inside
        center.setHovering(inside, on: display.displayID)
        if inside {
            closeTask?.cancel()
            guard !expanded else { return }
            IslandController.shared.islandWillGrow()
            guard config.openTrigger == .hover else { return }
            let delay = config.hoverDelay
            openTask?.cancel()
            openTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                // Only if the pointer is still really on it, not on an icon it passed on the way to.
                guard !Task.isCancelled, display.isOnIsland(screenPoint: NSEvent.mouseLocation) else { return }
                IslandCenter.shared.expand(on: display.displayID)
            }
        } else {
            openTask?.cancel()
            guard expanded else { return }
            closeSoon()
        }
    }

    /// Closes the open island in a moment, unless the pointer is back on it or on a bubble.
    private func closeSoon() {
        guard center.isExpanded(on: display.displayID) else { return }
        let delay = settings.config.closeDelay
        closeTask?.cancel()
        closeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, !isDropTargeted, IslandCenter.shared.holdOpen == 0 else { return }
            if display.isOnIsland(screenPoint: NSEvent.mouseLocation) {
                // Resting just outside a rounded corner: no more hover events come, so look again.
                if !display.isHovering, !isOnBubble { closeSoon() }
                return
            }
            IslandCenter.shared.collapse()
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

    private func glowColor(_ layout: IslandLayout, _ config: IslandConfig) -> Color {
        guard config.glow, layout.primary?.kind == .nowPlaying || layout.expanded,
              let tint = NowPlayingSource.shared.track?.tint else { return .clear }
        return tint.opacity(0.45)
    }
}

/// Something else that's live, as a round button beside the island. It lights up under the pointer,
/// says what it is, and a click opens its tab. It never trades places with the main one.
private struct IslandBubble: View {
    let activity: IslandActivity
    let size: CGFloat
    let scale: CGFloat
    let action: () -> Void
    let onHover: (Bool) -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            GlyphView(glyph: activity.leading, scale: scale)
                .frame(width: size, height: size)
                .background(Circle().fill(hovering ? IslandTheme.surfacePress : .clear))
                .background(Circle().fill(Color.black))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0; onHover($0) }
        .animation(IslandTheme.hover, value: hovering)
        .help("\(activity.title). Click to open.")
        .accessibilityLabel(activity.title)
    }
}
