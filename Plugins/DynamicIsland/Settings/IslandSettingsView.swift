import AppKit
import ApplicationServices
import KeyboardShortcuts
import PocketknifeKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings ▸ Dynamic Island. Every feature can be switched off, tuned and rearranged; changes
/// apply immediately.
struct IslandSettingsView: View {
    @Bindable private var settings = IslandSettings.shared
    @State private var expandedKinds: Set<ActivityKind> = []
    @State private var importError: String?

    var body: some View {
        Form {
            overviewSection
            activitiesSection
            lookSection
            behaviourSection
            layoutSection
            shortcutsSection
            statusSection
            backupSection
        }
        .formStyle(.grouped)
        .alert("Couldn't import settings", isPresented: Binding(get: { importError != nil },
                                                                 set: { if !$0 { importError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
    }

    // MARK: - Overview

    private var overviewSection: some View {
        Section {
            IslandPreview()
                .frame(maxWidth: .infinity)
                .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0))
            Toggle("Show the Dynamic Island", isOn: $settings.config.enabled)
            LabeledContent("Preset") {
                Picker("Preset", selection: Binding(
                    get: { settings.config.matchingPreset },
                    set: { settings.apply($0) })) {
                    ForEach(IslandPreset.allCases) { preset in
                        Text(preset.title).tag(preset).disabled(preset == .custom)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 340)
            }
        } footer: {
            Text("Minimal shows Now Playing, volume, charging, low battery and timers. Change anything below and the preset becomes Custom.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - Activities

    private var activitiesSection: some View {
        Section {
            let order = settings.config.fullPriority
            ForEach(Array(order.enumerated()), id: \.element) { index, kind in
                activityRow(kind, index: index, count: order.count)
            }
        } header: {
            HStack {
                Text("Activities")
                Spacer()
                Button("Reset") { settings.reset(.activities) }.buttonStyle(.link).font(.caption)
            }
        } footer: {
            Text("Higher in the list wins the space around the notch. Others show as bubbles beside it, or in the list when you open the island.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func activityRow(_ kind: ActivityKind, index: Int, count: Int) -> some View {
        let isOpen = Binding(get: { expandedKinds.contains(kind) },
                             set: { if $0 { expandedKinds.insert(kind) } else { expandedKinds.remove(kind) } })
        DisclosureGroup(isExpanded: isOpen) {
            KindOptionsView(kind: kind)
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(kind.color.gradient)
                    Image(systemName: kind.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                }
                .frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(kind.title)
                    Text(kind.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button { move(kind, by: -1) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.borderless).disabled(index == 0).help("Higher priority")
                Button { move(kind, by: 1) } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.borderless).disabled(index == count - 1).help("Lower priority")
                Toggle(kind.title, isOn: $settings.config[kind].isOn)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
    }

    private func move(_ kind: ActivityKind, by offset: Int) {
        var order = settings.config.fullPriority
        guard let index = order.firstIndex(of: kind), order.indices.contains(index + offset) else { return }
        order.swapAt(index, index + offset)
        settings.config.priority = order
    }

    // MARK: - Look

    private var lookSection: some View {
        Section {
            Picker("Built-in display", selection: $settings.config.builtInStyle) {
                ForEach(IslandStyle.allCases) { Text($0.title).tag($0) }
            }
            Picker("Other displays", selection: $settings.config.externalStyle) {
                Text("Small notch").tag(IslandStyle.notch)
                Text("Small pill").tag(IslandStyle.pill)
                Text("Off").tag(IslandStyle.off)
            }
            .pickerStyle(.segmented)
            if settings.config.externalStyle == .notch {
                pointsSlider("Small notch width", value: $settings.config.smallNotchWidth, range: 80...320, step: 5)
                pointsSlider("Small notch height", value: $settings.config.smallNotchHeight, range: 20...44, step: 1)
            }
            if settings.config.externalStyle == .pill {
                Toggle("Keep the pill showing when nothing is live", isOn: $settings.config.pillAtRest)
            }
            pointsSlider("Open width", value: $settings.config.openWidth, range: 300...600, step: 10)
            resetWidthRow
            pointsSlider("Open height (minimum)", value: $settings.config.openMinHeight, range: 0...360,
                         step: 10, zeroLabel: "Fit")
            LabeledContent("Pill size") {
                HStack {
                    Slider(value: $settings.config.pillSize, in: 0.7...1.8, step: 0.05)
                    Text("\(Int((settings.config.pillSize * 100).rounded()))%").monospacedDigit().frame(width: 44)
                }
            }
            pointsSlider("Pill extra width", value: $settings.config.pillExtraWidth, range: 0...200, step: 5)
            LabeledContent("Text size") {
                HStack {
                    Slider(value: $settings.config.textScale, in: 0.85...1.3, step: 0.05)
                    Text("\(Int((settings.config.textScale * 100).rounded()))%").monospacedDigit().frame(width: 44)
                }
            }
            Picker("Animation", selection: $settings.config.motion) {
                ForEach(MotionStyle.allCases) { Text($0.title).tag($0) }
            }
            Picker("When nothing is live", selection: $settings.config.rest) {
                ForEach(RestAccessory.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Soft glow in the album's colour", isOn: $settings.config.glow)
            Toggle("Magnetic: swells as the pointer comes near", isOn: $settings.config.magnetic)
            Toggle("Timers and downloads trace their progress around the island", isOn: $settings.config.outlineProgress)
            Toggle("Companion: a little face when something needs you or has finished", isOn: $settings.config.companion)
            Toggle("Shadow when open", isOn: $settings.config.shadow)
            Toggle(isOn: $settings.config.privacyDots) {
                Text("Camera and microphone dots")
                Text("A green or orange dot on every island while one is in use.")
            }
        } header: {
            sectionHeader("Look", reset: .look)
        } footer: {
            Text("Pick \"Drop-down only\" on a MacBook Pro that has Apple's own Dynamic Island: nothing is drawn over it, and the island opens as a drop-down under the menu bar.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Only there when the width was changed, or saved before the default did.
    @ViewBuilder
    private var resetWidthRow: some View {
        let standard = IslandConfig().openWidth
        if settings.config.openWidth != standard {
            LabeledContent {
                Button("Reset Width") { settings.config.openWidth = standard }.controlSize(.small)
            } label: {
                Text("The standard width is \(Int(standard)) pt.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Behaviour

    private var behaviourSection: some View {
        Section {
            Picker("Open with", selection: $settings.config.openTrigger) {
                ForEach(OpenTrigger.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if settings.config.openTrigger == .hover {
                secondsSlider("Hover delay", value: $settings.config.hoverDelay, range: 0...1)
            }
            secondsSlider("Close after the pointer leaves", value: $settings.config.closeDelay, range: 0...2)
            Toggle(isOn: $settings.config.avoidMenuBarIcons) {
                Text("Keep clear of menu bar icons")
                Text("The island stops before the nearest icon or menu, so you can always click them.")
            }
            Toggle("Close when clicking elsewhere", isOn: $settings.config.clickOutsideCloses)
            Toggle("Swipe up or down on it to dismiss", isOn: $settings.config.swipeToDismiss)
            Toggle("Swipe sideways to switch activity", isOn: $settings.config.swipeToSwitch)
            Toggle("Haptic tap when it opens", isOn: $settings.config.hapticOnOpen)
            Picker("Show on", selection: $settings.config.displays) {
                ForEach(DisplayChoice.allCases) { Text($0.title).tag($0) }
            }
            Picker("In full-screen apps", selection: $settings.config.fullScreen) {
                ForEach(FullScreenRule.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Hide from screenshots, recordings and screen sharing", isOn: $settings.config.hideFromCapture)
        } header: {
            sectionHeader("Behaviour", reset: .behaviour)
        } footer: {
            Text("\"Only important things\" keeps calls to attention in full screen: low battery, meetings and timers.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - Layout

    private var layoutSection: some View {
        Section {
            let panels = settings.config.panelOrder + ExpandedPanel.allCases.filter { !settings.config.panelOrder.contains($0) }
            ForEach(Array(panels.enumerated()), id: \.element) { index, panel in
                HStack {
                    Image(systemName: panel.symbol).frame(width: 20).foregroundStyle(.secondary)
                    Text(panel.title)
                    Spacer()
                    Button { movePanel(panel, by: -1, in: panels) } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.borderless).disabled(index == 0)
                    Button { movePanel(panel, by: 1, in: panels) } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.borderless).disabled(index == panels.count - 1)
                    Toggle(panel.title, isOn: Binding(
                        get: { !settings.config.hiddenPanels.contains(panel) },
                        set: { visible in
                            if visible { settings.config.hiddenPanels.removeAll { $0 == panel } }
                            else if !settings.config.hiddenPanels.contains(panel) { settings.config.hiddenPanels.append(panel) }
                        }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .disabled(panel == .activities)
                }
            }
            Toggle(isOn: $settings.config.rememberTab) {
                Text("Remember the last tab")
                Text("The island opens on the tab you used last.")
            }
            Picker(settings.config.rememberTab ? "Otherwise open on" : "Open on", selection: $settings.config.defaultPanel) {
                Text("What's live (automatic)").tag(ExpandedPanel?.none)
                ForEach(ExpandedPanel.allCases) { Text($0.title).tag(ExpandedPanel?.some($0)) }
            }
        } header: {
            sectionHeader("Open island layout", reset: .layout)
        } footer: {
            Text("The panels you can switch between when the island is open, in this order.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func movePanel(_ panel: ExpandedPanel, by offset: Int, in panels: [ExpandedPanel]) {
        var order = panels
        guard let index = order.firstIndex(of: panel), order.indices.contains(index + offset) else { return }
        order.swapAt(index, index + offset)
        settings.config.panelOrder = order
    }

    // MARK: - Shortcuts

    private var shortcutsSection: some View {
        Section("Shortcuts") {
            LabeledContent("Open or close the island") { KeyboardShortcuts.Recorder(for: .islandToggle) }
            LabeledContent("Open the shelf") { KeyboardShortcuts.Recorder(for: .islandShelf) }
            LabeledContent("Start or stop a quick timer") { KeyboardShortcuts.Recorder(for: .islandTimer) }
            LabeledContent("Play / pause") { KeyboardShortcuts.Recorder(for: .islandPlayPause) }
            LabeledContent("Dismiss what's showing") { KeyboardShortcuts.Recorder(for: .islandDismiss) }
        }
    }

    // MARK: - Status

    private var statusSection: some View {
        Section {
            ForEach(IslandController.shared.sourceStatuses) { item in
                LabeledContent(item.name) {
                    HStack(spacing: 6) {
                        Circle().fill(item.status.color).frame(width: 7, height: 7)
                        Text(item.status.text).foregroundStyle(.secondary)
                        if case .needsPermission = item.status {
                            Button("Fix") { requestPermission(for: item.status) }.controlSize(.small)
                        }
                    }
                }
            }
            CPUReadout()
            HStack {
                Spacer()
                Button("Check again") { IslandController.shared.retrySources() }
            }
        } header: {
            Text("Status")
        } footer: {
            Text("Anything switched off isn't running at all, so it uses no battery.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func requestPermission(for status: SourceStatus) {
        guard case .needsPermission(let what) = status else { return }
        let anchor: String
        switch what {
        case "Accessibility":
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            anchor = "Privacy_Accessibility"
        case "Calendars": anchor = "Privacy_Calendars"
        case "Downloads folder": anchor = "Privacy_FilesAndFolders"
        default: anchor = "Privacy"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Backup

    private var backupSection: some View {
        Section("Backup and reset") {
            HStack {
                Button("Export Settings…", action: exportSettings)
                Button("Import Settings…", action: importSettings)
                Spacer()
                Menu("Reset") {
                    ForEach(IslandSettings.Section.allCases) { section in
                        Button("Reset \(section.title)") { settings.reset(section) }
                    }
                    Divider()
                    Button("Reset Everything", role: .destructive) { settings.resetAll() }
                }
                .fixedSize()
            }
        }
    }

    private func exportSettings() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Dynamic Island Settings.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url, let data = try? settings.exportData() else { return }
        try? data.write(to: url)
    }

    private func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try settings.importData(Data(contentsOf: url))
        } catch {
            importError = error.localizedDescription
        }
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String, reset: IslandSettings.Section) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button("Reset") { settings.reset(reset) }.buttonStyle(.link).font(.caption)
        }
    }

    private func pointsSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                              step: Double, zeroLabel: String? = nil) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range, step: step)
                Text(value.wrappedValue == 0 && zeroLabel != nil ? zeroLabel! : "\(Int(value.wrappedValue)) pt")
                    .monospacedDigit().frame(width: 52)
            }
        }
    }

    private func secondsSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range, step: 0.05)
                Text(String(format: "%.2f s", value.wrappedValue)).monospacedDigit().frame(width: 52)
            }
        }
    }
}

// MARK: - Per-activity options

/// The controls inside one activity's row: how it shows, plus that feature's own options.
struct KindOptionsView: View {
    let kind: ActivityKind
    @Bindable private var settings = IslandSettings.shared

    var body: some View {
        Group {
            Picker("Appears", selection: $settings.config[kind].display) {
                ForEach(ActivityDisplay.allCases) { Text($0.title).tag($0) }
            }
            if kind.isTransient {
                LabeledContent("Stays for") {
                    HStack {
                        Slider(value: $settings.config[kind].seconds, in: 1...10, step: 0.5)
                        Text(String(format: "%.1f s", settings.config[kind].seconds)).monospacedDigit().frame(width: 44)
                    }
                }
            }
            Toggle("Sound when it appears", isOn: $settings.config[kind].sound)
            Toggle("Haptic tap when it appears", isOn: $settings.config[kind].haptic)

            featureOptions

            HStack {
                if let note = kind.permissionNote {
                    Label("Uses \(note)", systemImage: "lock.shield").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Try It") { IslandSamples.show(kind) }
                    .disabled(!canTry)
            }
        }
        .padding(.leading, 4)
    }

    /// Questions from Claude have their own switch, so their sample works with messages off.
    private var canTry: Bool {
        settings.isOn(kind) || (kind == .inbox && settings.config.enabled && settings.config.inbox.askInIsland)
    }

    @ViewBuilder
    private var featureOptions: some View {
        switch kind {
        case .nowPlaying:
            Picker(selection: $settings.config.nowPlaying.look) {
                ForEach(NowPlayingLook.allCases) { Text($0.title).tag($0) }
            } label: {
                Text("Player look")
                Text("The record turns while music plays; the cover stays still.")
            }
            Toggle("Album artwork", isOn: $settings.config.nowPlaying.showArtwork)
            Toggle("Bars follow the music (listens through Screen Recording)", isOn: $settings.config.musicReactiveBars)
            Picker("Waveform", selection: $settings.config.nowPlaying.waveform) {
                ForEach(WaveformStyle.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Progress bar you can drag", isOn: $settings.config.nowPlaying.scrubber)
            Toggle("15-second skip buttons", isOn: $settings.config.nowPlaying.skipButtons)
            Toggle("Synced lyrics (from LRCLIB)", isOn: $settings.config.nowPlaying.lyrics)
            Toggle("Sound output picker", isOn: $settings.config.nowPlaying.outputPicker)
            LabeledContent("Hide when paused for") {
                HStack {
                    Slider(value: $settings.config.nowPlaying.hideAfterPausedMinutes, in: 0...30, step: 1)
                    Text(settings.config.nowPlaying.hideAfterPausedMinutes == 0 ? "Never"
                         : "\(Int(settings.config.nowPlaying.hideAfterPausedMinutes)) min").frame(width: 52)
                }
            }
            ListField(title: "Ignore apps (bundle ids)", values: $settings.config.nowPlaying.ignoredApps,
                      placeholder: "com.google.Chrome")
            Text(NowPlayingSource.adapterPaths() != nil
                 ? "Works with every app that plays media."
                 : "Works with Music and Spotify. Bundle MediaRemoteAdapter to support every app (see the tool's README).")
                .font(.caption).foregroundStyle(.secondary)
        case .volumeHUD:
            Toggle("Replace the system volume display", isOn: $settings.config.hud.replaceSystemHUD)
            Picker("Steps", selection: $settings.config.hud.steps) {
                Text("16").tag(16.0); Text("32").tag(32.0); Text("64").tag(64.0)
            }
            .pickerStyle(.segmented)
            Text("Replacing the system display takes over the volume keys, which needs Accessibility. Option-Shift gives finer steps.")
                .font(.caption).foregroundStyle(.secondary)
        case .brightnessHUD:
            Toggle("Also for external displays", isOn: $settings.config.hud.brightnessOnExternal)
            Text("Takes over the brightness keys (Accessibility) and sets the display under the pointer, external monitors included.")
                .font(.caption).foregroundStyle(.secondary)
        case .charging:
            Toggle("Charge animation", isOn: $settings.config.battery.chargingAnimation)
            Toggle("Show adapter watts and time to full", isOn: $settings.config.battery.showWattsAndTime)
        case .lowBattery:
            LabeledContent("Warn at") {
                HStack {
                    Slider(value: $settings.config.battery.lowThreshold, in: 5...40, step: 1)
                    Text("\(Int(settings.config.battery.lowThreshold))%").monospacedDigit().frame(width: 40)
                }
            }
        case .bluetooth:
            Toggle("Show each AirPod and the case", isOn: $settings.config.bluetooth.showEachBud)
            ListField(title: "Only these devices", values: $settings.config.bluetooth.allowedDevices,
                      placeholder: "AirPods, Keyboard (empty = all)")
        case .timer:
            IntListField(title: "Quick timers (minutes)", values: $settings.config.timer.presets)
            Stepper("Pomodoro focus: \(Int(settings.config.timer.pomodoroWork)) min",
                    value: $settings.config.timer.pomodoroWork, in: 5...90, step: 5)
            Stepper("Pomodoro break: \(Int(settings.config.timer.pomodoroBreak)) min",
                    value: $settings.config.timer.pomodoroBreak, in: 1...30, step: 1)
            Toggle("Sound when a timer ends", isOn: $settings.config.timer.endSound)
        case .microphone, .camera:
            Text(settings.config.privacyDots
                 ? "Already shown as a small dot. Turn off the dots under Look to show it as an activity instead."
                 : "Shows while any app uses it. macOS doesn't tell other apps which one.")
                .font(.caption).foregroundStyle(.secondary)
        case .calendar:
            LabeledContent("Heads-up") {
                HStack {
                    Slider(value: $settings.config.calendar.leadMinutes, in: 1...30, step: 1)
                    Text("\(Int(settings.config.calendar.leadMinutes)) min before").frame(width: 100)
                }
            }
            Stepper(value: $settings.config.calendar.daysAhead, in: 1...7, step: 1) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Days ahead: \(Int(settings.config.calendar.daysAhead))")
                    Text("How many days after today the Calendar tab lists.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle("Only meetings with a video link", isOn: $settings.config.calendar.onlyWithLinks)
            CalendarPicker()
        case .shelf:
            Picker("Keep files", selection: $settings.config.shelf.keepHours) {
                Text("Until Pocketknife quits").tag(0.0)
                Text("1 hour").tag(1.0)
                Text("8 hours").tag(8.0)
                Text("1 day").tag(24.0)
                Text("1 week").tag(168.0)
            }
            Stepper("Keep up to \(Int(settings.config.shelf.maxItems)) files",
                    value: $settings.config.shelf.maxItems, in: 1...50)
            Toggle("AirDrop button", isOn: $settings.config.shelf.airDrop)
        case .download:
            ListField(title: "Watch folders", values: $settings.config.downloads.folders, placeholder: "~/Downloads")
        case .notification:
            Toggle("Show the message text", isOn: $settings.config.notifications.showText)
            ListField(title: "Only these apps", values: $settings.config.notifications.allowedApps,
                      placeholder: "Messages, Slack (empty = all)")
            Text("Reads banners through Accessibility, on this Mac only. The system banner still shows as well.")
                .font(.caption).foregroundStyle(.secondary)
        case .runaway:
            LabeledContent("CPU at or above") {
                HStack {
                    Slider(value: $settings.config.runaway.cpuPercent, in: 50...400, step: 10)
                    Text("\(Int(settings.config.runaway.cpuPercent))%").monospacedDigit().frame(width: 44)
                }
            }
            LabeledContent("For at least") {
                HStack {
                    Slider(value: $settings.config.runaway.minutes, in: 1...30, step: 1)
                    Text("\(Int(settings.config.runaway.minutes)) min").frame(width: 44)
                }
            }
            ListField(title: "Ignore apps", values: $settings.config.runaway.ignoredApps, placeholder: "Xcode, Final Cut Pro")
            Text("100% = one full CPU core. Checks every 30 seconds while on.")
                .font(.caption).foregroundStyle(.secondary)
        case .inbox:
            Toggle("Open the island when a message arrives", isOn: $settings.config.inbox.autoExpand)
            AskSettingsView()
            InboxHelp()
        case .clipboard:
            Toggle(isOn: $settings.config.announceEveryCopy) {
                Text("Every copy")
                Text("Also shows plain text, files and links, not only colours, sums and images.")
            }
            Text("Copies from password managers are never shown. Text from images is read on this Mac; nothing is uploaded unless you ask Claude.")
                .font(.caption).foregroundStyle(.secondary)
        case .screenshot:
            Text("Watches \(ScreenshotSource.screenshotFolder.path). Copy Text reads the screenshot on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
        case .watch:
            Button("Watch Part of a Window…") { WatchSource.shared.pickRegion() }
            Text("Drag over a build log, a progress bar, a price or a chat. Pictures stay on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
        case .agents:
            Text("Reads Claude Code's and Codex's local session logs (~/.claude, ~/.codex). Nothing leaves this Mac.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Edits a list of strings as one comma-separated line.
struct ListField: View {
    let title: String
    @Binding var values: [String]
    var placeholder = ""
    @State private var text = ""

    var body: some View {
        LabeledContent(title) {
            TextField(title, text: $text, prompt: Text(placeholder))
                .labelsHidden()
                .onSubmit(commit)
                .onAppear { text = values.joined(separator: ", ") }
                .onChange(of: values) { _, new in text = new.joined(separator: ", ") }
                .onDisappear(perform: commit)
        }
    }

    private func commit() {
        let parsed = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parsed != values { values = parsed }
    }
}

struct IntListField: View {
    let title: String
    @Binding var values: [Int]

    var body: some View {
        ListField(title: title, values: Binding(
            get: { values.map(String.init) },
            set: { values = $0.compactMap { Int($0) }.filter { $0 > 0 && $0 <= 600 } }),
                  placeholder: "1, 3, 5, 10")
    }
}

struct CalendarPicker: View {
    @Bindable private var settings = IslandSettings.shared

    var body: some View {
        let calendars = CalendarSource.shared.calendars()
        if !calendars.isEmpty {
            DisclosureGroup("Calendars") {
                ForEach(calendars) { calendar in
                    Toggle(isOn: Binding(
                        get: { !settings.config.calendar.excludedCalendars.contains(calendar.id) },
                        set: { on in
                            if on { settings.config.calendar.excludedCalendars.removeAll { $0 == calendar.id } }
                            else { settings.config.calendar.excludedCalendars.append(calendar.id) }
                            CalendarSource.shared.reload()
                        })) {
                        HStack {
                            Circle().fill(calendar.color).frame(width: 8, height: 8)
                            Text(calendar.title)
                        }
                    }
                }
            }
        }
    }
}

struct InboxHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Scripts, Shortcuts (Run Shell Script) and coding agents can post here with the island-notify command, or by dropping a JSON file in the inbox folder.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if let script = InboxSource.notifyScript {
                    Button("Copy island-notify Path") { copy(script.path) }
                    Button("Copy Claude Code Hook") {
                        copy(#"{"hooks":{"Notification":[{"hooks":[{"type":"command","command":"'\#(script.path)' --title 'Claude Code' --message 'Needs your input' --symbol sparkles --sticky --id claude"}]}],"Stop":[{"hooks":[{"type":"command","command":"'\#(script.path)' --title 'Claude Code' --message 'Finished' --symbol checkmark.circle.fill --color green --id claude"}]}]}}"#)
                    }
                }
                Button("Show Inbox Folder") {
                    try? FileManager.default.createDirectory(at: InboxSource.folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(InboxSource.folder)
                }
            }
            .controlSize(.small)
        }
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        Toast.shared.show("Copied")
    }
}

/// Pocketknife's CPU use, measured every 2 seconds only while this page is open.
struct CPUReadout: View {
    @State private var last: (cpu: Double, at: Date)?
    @State private var percent: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            LabeledContent("Pocketknife CPU right now") {
                Text(percent.map { String(format: "%.1f%%", $0) } ?? "…").monospacedDigit().foregroundStyle(.secondary)
            }
            .onChange(of: context.date) { _, date in
                let cpu = IslandController.processCPUSeconds()
                if let last { percent = max(0, (cpu - last.cpu) / date.timeIntervalSince(last.at) * 100) }
                last = (cpu, date)
            }
        }
    }
}

// MARK: - Preview

/// A small live copy of the island at the top of the settings page.
struct IslandPreview: View {
    private var settings: IslandSettings { .shared }
    private var center: IslandCenter { .shared }

    var body: some View {
        let primary = center.primary
        VStack(spacing: 6) {
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .windowBackgroundColor).opacity(0.6))
                    .frame(width: 340, height: 56)
                HStack(spacing: 0) {
                    if let primary {
                        GlyphView(glyph: primary.leading, scale: settings.config.textScale)
                            .frame(width: primary.leading.preferredWidth * settings.config.textScale)
                        Spacer(minLength: 70)
                        GlyphView(glyph: primary.trailing, scale: settings.config.textScale)
                            .frame(width: primary.trailing.preferredWidth * settings.config.textScale)
                    }
                }
                .padding(.horizontal, 10)
                .frame(width: primary == nil ? 90 : nil, height: 24)
                .frame(minWidth: 90)
                .background(IslandShape(topRadius: 5, bottomRadius: 9, isPill: false).fill(Color.black))
                .environment(\.colorScheme, .dark)
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: primary?.id)
            Text(primary.map { "Showing: \($0.title)" } ?? "Nothing live right now. Use Try It on any activity below.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
