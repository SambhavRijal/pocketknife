import AppKit
import PocketknifeKit
import QuickLookThumbnailing
import SwiftUI

/// The open island: a row of panel tabs beside the camera, then the chosen panel.
struct IslandExpandedView: View {
    let topInset: CGFloat
    let scale: CGFloat

    private var center: IslandCenter { .shared }
    private var settings: IslandSettings { .shared }
    @Namespace private var tabSelection

    var body: some View {
        let panels = availablePanels
        let selected = currentPanel(in: panels)

        VStack(alignment: .leading, spacing: 12) {
            header(panels, selected)
                .frame(height: max(24, topInset))
            Group {
                switch selected {
                case .nowPlaying: NowPlayingPanel()
                case .timers: TimersPanel()
                case .shelf: ShelfPanel()
                case .calendar: CalendarPanel()
                case .activities: ActivitiesPanel()
                case .claude: ClaudePanel()
                case .notes: NotesPanel()
                case .mirror: MirrorPanel()
                case .watch: WatchPanel()
                case .agents: AgentsPanel()
                case .menuBar: MenuBarPanel()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(selected)
            .transition(AnyTransition(.blurReplace).animation(.smooth(duration: 0.26)))
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 18)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private var availablePanels: [ExpandedPanel] {
        let panels = settings.config.visiblePanels.filter { panel in
            switch panel {
            case .nowPlaying: settings.isOn(.nowPlaying) && NowPlayingSource.shared.track != nil
            case .timers: settings.isOn(.timer)
            case .shelf: settings.isOn(.shelf)
            case .calendar: settings.isOn(.calendar) && CalendarSource.shared.status == .running
            case .activities, .claude, .notes, .mirror, .menuBar: true
            case .watch: settings.isOn(.watch)
            case .agents: settings.isOn(.agents)
            }
        }
        return panels.isEmpty ? [.activities] : panels
    }

    private func currentPanel(in panels: [ExpandedPanel]) -> ExpandedPanel {
        if let chosen = center.selectedPanel, panels.contains(chosen) { return chosen }
        if let preferred = settings.config.defaultPanel, panels.contains(preferred) { return preferred }
        let fromActivity: ExpandedPanel? = switch center.primary?.kind {
        case .nowPlaying: .nowPlaying
        case .timer: .timers
        case .shelf: .shelf
        case .calendar: .calendar
        case .watch: .watch
        case .agents: .agents
        case nil: nil
        default: .activities
        }
        if let fromActivity, panels.contains(fromActivity) { return fromActivity }
        return panels.first ?? .activities
    }

    private func header(_ panels: [ExpandedPanel], _ selected: ExpandedPanel) -> some View {
        HStack(spacing: 4) {
            if settings.config.companion {
                CompanionView(mood: center.companionMood ?? (NowPlayingSource.shared.track?.isPlaying == true ? .vibing : .idle),
                              size: 18, anchor: CGPoint(x: NSScreen.main?.frame.midX ?? 0, y: NSScreen.main?.frame.maxY ?? 0))
                    .padding(.trailing, 4)
            }
            if panels.count > 1 {
                ForEach(panels) { panel in
                    Button {
                        withAnimation(.spring(duration: 0.32, bounce: 0.2)) { center.selectedPanel = panel }
                    } label: {
                        Image(systemName: panel.symbol)
                            .font(.system(size: 11.5, weight: .semibold))
                            .symbolRenderingMode(.hierarchical)
                            .frame(width: 26, height: 22)
                            .background {
                                // One pill that slides between tabs instead of blinking.
                                if panel == selected {
                                    Capsule().fill(Color.white.opacity(0.18))
                                        .matchedGeometryEffect(id: "tab", in: tabSelection)
                                }
                            }
                            .foregroundStyle(.white.opacity(panel == selected ? 1 : 0.5))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(IslandPressStyle())
                    .help(panel.title)
                    .accessibilityLabel(panel.title)
                }
            }
            Spacer(minLength: 0)
            Button {
                center.collapse()
                PocketknifeHost.openSettings(.dynamicIsland)
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
            .help("Dynamic Island settings")
        }
    }
}

// MARK: - Shared bits

/// Buttons in the island: brighten on hover, give under the finger with a quick spring.
struct IslandPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(duration: 0.22, bounce: 0.35), value: configuration.isPressed)
    }
}

struct IslandChip: View {
    let title: String
    var symbol: String?
    var prominent = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).symbolRenderingMode(.hierarchical) }
                Text(title)
                    .lineLimit(1)
            }
            .font(.system(size: 12, weight: .semibold))
            .fixedSize()
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(prominent
                    ? AnyShapeStyle(LinearGradient(colors: [Color.accentColor.opacity(0.95), Color.accentColor.opacity(0.75)],
                                                   startPoint: .top, endPoint: .bottom))
                    : AnyShapeStyle(Color.white.opacity(hovering ? 0.2 : 0.12)))
            )
            .overlay(Capsule().strokeBorder(Color.white.opacity(prominent ? 0.18 : 0.06), lineWidth: 0.5))
            .foregroundStyle(.white)
            .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct IslandIconButton: View {
    let symbol: String
    var size: CGFloat = 15
    var help: String = ""
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: size + 16, height: size + 12)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.12 : 0)).padding(2))
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
        .accessibilityLabel(help)
    }
}

func formatClock(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

// MARK: - Now Playing

struct NowPlayingPanel: View {
    private var source: NowPlayingSource { .shared }
    private var options: NowPlayingOptions { IslandSettings.shared.config.nowPlaying }
    @State private var dragPosition: Double?

    var body: some View {
        if let track = source.track {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    artwork(track)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title.isEmpty ? "Not Playing" : track.title)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        Text([track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " — "))
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                        if options.lyrics {
                            TimelineView(.animation(minimumInterval: 0.5, paused: !track.isPlaying)) { context in
                                if let line = LyricsSource.shared.line(at: track.position(at: context.date)) {
                                    Text(line)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(track.tint)
                                        .lineLimit(1)
                                        .transition(.opacity)
                                        .id(line)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 8)
                    if options.waveform != .off {
                        WaveformView(color: NSColor(options.waveform == .tinted ? track.tint : .white),
                                     isPlaying: track.isPlaying)
                            .frame(width: 22, height: 18)
                    }
                }

                if options.scrubber, track.duration > 0 {
                    scrubber(track)
                }

                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    if options.skipButtons {
                        IslandIconButton(symbol: "gobackward.15", help: "Back 15 seconds") { source.skip(by: -15) }
                    }
                    IslandIconButton(symbol: "backward.fill", help: "Previous") { source.previous() }
                    IslandIconButton(symbol: track.isPlaying ? "pause.fill" : "play.fill", size: 22,
                                     help: track.isPlaying ? "Pause" : "Play") { source.playPause() }
                        .contentTransition(.symbolEffect(.replace))
                    IslandIconButton(symbol: "forward.fill", help: "Next") { source.next() }
                    if options.skipButtons {
                        IslandIconButton(symbol: "goforward.15", help: "Forward 15 seconds") { source.skip(by: 15) }
                    }
                    Spacer(minLength: 0)
                }
                .overlay(alignment: .trailing) {
                    if options.outputPicker { outputMenu }
                }
            }
        } else {
            Text("Nothing is playing")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.6))
        }
    }

    @ViewBuilder
    private func artwork(_ track: NowPlayingTrack) -> some View {
        Group {
            if options.showArtwork, let image = track.artwork {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else if let bundleID = track.bundleID {
                Image(nsImage: AppIconCache.icon(for: bundleID)).resizable().padding(6)
            } else {
                Image(systemName: "music.note").font(.system(size: 24)).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.white.opacity(0.1))
            }
        }
        .frame(width: 58, height: 58)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if options.showArtwork, track.artwork != nil, let bundleID = track.bundleID {
                Image(nsImage: AppIconCache.icon(for: bundleID))
                    .resizable()
                    .frame(width: 18, height: 18)
                    .offset(x: 4, y: 4)
            }
        }
    }

    private func scrubber(_ track: NowPlayingTrack) -> some View {
        TimelineView(.animation(minimumInterval: 0.5, paused: !track.isPlaying || dragPosition != nil)) { context in
            let position = dragPosition ?? track.position(at: context.date)
            let fraction = track.duration > 0 ? min(1, max(0, position / track.duration)) : 0
            VStack(spacing: 4) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.2))
                        Capsule().fill(Color.white.opacity(0.85))
                            .frame(width: proxy.size.width * fraction)
                    }
                    .frame(height: dragPosition == nil ? 4 : 7)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let f = min(1, max(0, value.location.x / max(proxy.size.width, 1)))
                            dragPosition = f * track.duration
                        }
                        .onEnded { _ in
                            if let target = dragPosition { source.seek(to: target) }
                            dragPosition = nil
                        })
                }
                .frame(height: 10)
                HStack {
                    Text(formatClock(position))
                    Spacer()
                    Text("-" + formatClock(max(0, track.duration - position)))
                }
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))
            }
        }
    }

    private var outputMenu: some View {
        Menu {
            ForEach(AudioHUDSource.outputDevices(), id: \.id) { device in
                Button {
                    AudioHUDSource.setDefaultOutput(device.id)
                } label: {
                    if device.isDefault {
                        Label(device.name, systemImage: "checkmark")
                    } else {
                        Text(device.name)
                    }
                }
            }
        } label: {
            Image(systemName: "airplayaudio")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sound output")
    }
}

// MARK: - Timers

struct TimersPanel: View {
    private var source: TimerSource { .shared }
    private var options: TimerOptions { IslandSettings.shared.config.timer }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(source.timers) { timer in
                TimerCard(timer: timer)
            }

            // The two modes get real tiles, so their names have room and never wrap.
            HStack(spacing: 8) {
                TimerModeTile(title: "Pomodoro", detail: "\(Int(options.pomodoroWork)) min focus",
                              symbol: "leaf.fill", tint: .red) { source.startPomodoro() }
                TimerModeTile(title: "Stopwatch", detail: "Count up",
                              symbol: "stopwatch.fill", tint: .orange) { source.startStopwatch() }
            }

            // Presets scroll sideways instead of being squeezed into one line.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(options.presets, id: \.self) { minutes in
                        IslandChip(title: "\(minutes) min", symbol: "timer") {
                            source.startCountdown(minutes: Double(minutes))
                        }
                    }
                }
            }
        }
    }
}

/// One running timer: big numbers, its progress, and round controls.
struct TimerCard: View {
    let timer: IslandTimer
    private var source: TimerSource { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: timer.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(timer.color)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(timer.color.opacity(0.18)))
                VStack(alignment: .leading, spacing: 0) {
                    Text(timer.isPaused ? "\(timer.label) · Paused" : timer.label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                    timerText
                        .font(.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(timer.isPaused ? Color.white.opacity(0.55) : Color.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer(minLength: 8)
                if timer.mode != .stopwatch {
                    roundButton(timer.isPaused ? "play.fill" : "pause.fill", tint: timer.color,
                                help: timer.isPaused ? "Resume" : "Pause") {
                        timer.isPaused ? source.resume(timer.id) : source.pause(timer.id)
                    }
                }
                roundButton("xmark", tint: .white, help: "Stop") { source.cancel(timer.id) }
            }
            if timer.mode != .stopwatch, timer.duration > 0 {
                progress
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.07)))
    }

    @ViewBuilder
    private var timerText: some View {
        switch timer.mode {
        case .stopwatch:
            if let start = timer.startDate { Text(start, style: .timer) }
        default:
            if let end = timer.endDate, !timer.isPaused {
                Text(timerInterval: Date()...max(end, Date()), countsDown: true)
            } else {
                Text(formatClock(timer.pausedRemaining ?? timer.duration))
            }
        }
    }

    /// Redraws once a second, and only while the island is open.
    private var progress: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = timer.endDate.map { max(0, $0.timeIntervalSince(context.date)) }
                ?? timer.pausedRemaining ?? timer.duration
            let done = timer.duration > 0 ? min(1, max(0, 1 - remaining / timer.duration)) : 0
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(timer.color).frame(width: max(4, proxy.size.width * done))
                }
            }
            .frame(height: 4)
            .animation(.linear(duration: 1), value: done)
        }
    }

    private func roundButton(_ symbol: String, tint: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(Circle().fill(tint.opacity(0.18)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A big button that starts Pomodoro or the stopwatch.
struct TimerModeTile: View {
    let title: String
    let detail: String
    let symbol: String
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(tint.opacity(0.18)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(hovering ? 0.13 : 0.08)))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

// MARK: - Shelf

struct ShelfPanel: View {
    private var store: ShelfStore { .shared }
    private var options: ShelfOptions { IslandSettings.shared.config.shelf }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.isDraggingFiles {
                DropZone(hasItems: !store.items.isEmpty)
            } else if store.items.isEmpty {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.25), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .frame(height: 76)
                    .overlay(
                        VStack(spacing: 4) {
                            Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 18))
                            Text("Drop files here to keep them for later").font(.system(size: 11.5))
                        }
                        .foregroundStyle(.white.opacity(0.6))
                    )
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(store.items) { item in
                            ShelfItemView(item: item)
                        }
                    }
                }
                HStack(spacing: 6) {
                    if options.airDrop {
                        IslandChip(title: "AirDrop", symbol: "square.and.arrow.up") { store.airDrop(store.items) }
                    }
                    IslandChip(title: "Clear", symbol: "trash") { store.clear() }
                    Spacer()
                    Text("\(store.items.count) item\(store.items.count == 1 ? "" : "s") · drag out to use")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
        }
    }
}

/// Shown while files are dragged anywhere on screen: the island has opened to catch them.
struct DropZone: View {
    let hasItems: Bool
    @State private var pulse = false

    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(pulse ? 0.95 : 0.5),
                          style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.accentColor.opacity(pulse ? 0.16 : 0.08)))
            .frame(height: 104)
            .overlay(
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .symbolEffect(.bounce, value: pulse)
                    Text("Drop to keep it on the Shelf")
                        .font(.system(size: 13, weight: .semibold))
                    Text(hasItems ? "Adds to what's already there" : "Drag it back out whenever you need it")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                }
            )
            .onAppear {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
            }
    }
}

struct ShelfItemView: View {
    let item: ShelfItem
    @State private var thumbnail: NSImage?
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: thumbnail ?? NSWorkspace.shared.icon(forFile: item.url.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 52, height: 52)
            Text(item.url.lastPathComponent)
                .font(.system(size: 10))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 70)
        }
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(hovering ? 0.12 : 0.05)))
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button { ShelfStore.shared.remove(item) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.8))
                }
                .buttonStyle(.plain)
                .offset(x: 3, y: -3)
            }
        }
        .onHover { hovering = $0 }
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(item.url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Button("AirDrop") { ShelfStore.shared.airDrop([item]) }
            Divider()
            Button("Remove from Shelf") { ShelfStore.shared.remove(item) }
        }
        .task(id: item.url) {
            let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 52, height: 52),
                                                       scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                       representationTypes: .thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                thumbnail = rep.nsImage
            }
        }
    }
}

// MARK: - Calendar

struct CalendarPanel: View {
    private var source: CalendarSource { .shared }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            MonthGrid()
                .frame(width: 168)
            VStack(alignment: .leading, spacing: 8) {
                Text(Date().formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(.system(size: 13, weight: .semibold))
                let events = Array(source.upcoming.prefix(3))
                if events.isEmpty {
                    Text("Nothing else today")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.55))
                }
                ForEach(events, id: \.id) { event in
                    let live = event.start <= Date() && event.end > Date()
                    HStack(spacing: 10) {
                        Capsule().fill(event.color).frame(width: 4, height: 32)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(event.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(live ? "Now · until \(event.end.formatted(date: .omitted, time: .shortened))" : event.timeText)
                                .font(.system(size: 11))
                                .foregroundStyle(live ? event.color : Color.white.opacity(0.6))
                        }
                        Spacer(minLength: 4)
                        if let link = event.joinURL {
                            IslandChip(title: "Join", symbol: "video.fill", prominent: true) {
                                NSWorkspace.shared.open(link)
                                IslandCenter.shared.collapse()
                            }
                        }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(live ? event.color.opacity(0.14) : Color.white.opacity(0.05)))
                }
            }
        }
    }
}

/// This month at a glance, today ringed.
struct MonthGrid: View {
    @State private var offset = 0

    var body: some View {
        let calendar = Calendar.current
        let today = Date()
        let month = calendar.date(byAdding: .month, value: offset, to: today) ?? today
        let start = calendar.date(from: calendar.dateComponents([.year, .month], from: month)) ?? month
        let days = calendar.range(of: .day, in: .month, for: start)?.count ?? 30
        let lead = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let ordered = Array(symbols[(calendar.firstWeekday - 1)...] + symbols[..<(calendar.firstWeekday - 1)])

        VStack(spacing: 6) {
            HStack {
                Text(start.formatted(.dateTime.month(.wide).year()))
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                IslandIconButton(symbol: "chevron.left", size: 9, help: "Previous month") { withAnimation(.smooth) { offset -= 1 } }
                IslandIconButton(symbol: "chevron.right", size: 9, help: "Next month") { withAnimation(.smooth) { offset += 1 } }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 3) {
                ForEach(Array(ordered.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.4))
                }
                ForEach(0..<(lead + days), id: \.self) { index in
                    if index < lead {
                        Color.clear.frame(height: 18)
                    } else {
                        let day = index - lead + 1
                        let isToday = offset == 0 && day == calendar.component(.day, from: today)
                        Text("\(day)")
                            .font(.system(size: 10.5, weight: isToday ? .bold : .medium).monospacedDigit())
                            .foregroundStyle(isToday ? Color.black : .white.opacity(0.85))
                            .frame(width: 20, height: 18)
                            .background(Circle().fill(isToday ? Color.white : .clear))
                    }
                }
            }
            .id(offset)
            .transition(AnyTransition(.blurReplace))
        }
    }
}

// MARK: - Activities

struct ActivitiesPanel: View {
    private var center: IslandCenter { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let items = center.listed
            if items.isEmpty {
                Text("Nothing live right now")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }
            ForEach(items) { activity in
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 10) {
                        GlyphView(glyph: activity.leading, scale: 1.25)
                            .frame(width: 34, height: 34)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(activity.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            if let subtitle = activity.subtitle {
                                Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.6)).lineLimit(2)
                            }
                        }
                        Spacer(minLength: 6)
                        IslandIconButton(symbol: "xmark", size: 10, help: "Dismiss") { center.end(id: activity.id) }
                    }
                    // Actions get their own line, so the title is never squeezed.
                    if !activity.actions.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(activity.actions) { action in
                                    IslandChip(title: action.title, symbol: action.symbol, prominent: action.isProminent) {
                                        action.run()
                                    }
                                }
                            }
                        }
                        .padding(.leading, 44)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.06)))
            }
        }
    }
}
