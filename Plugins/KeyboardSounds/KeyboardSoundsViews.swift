import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

// MARK: - Settings Page

/// Settings ▸ Keyboard Sounds.
struct KeyboardSoundsSettingsView: View {
    @Bindable private var engine = KeyboardSoundEngine.shared
    private let permissions = Permissions.shared
    @State private var filter: SwitchAcousticProfile?
    @State private var testText = ""

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 22) {
                statusCard
                switchCard
                soundCard
                toneCard
                feelCard
                testPadCard
                behaviourCard
                restoreRow
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 30)
            .padding(.top, 4)
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .pkAccent()
        .task {
            // Accessibility doesn't notify on change; keep the button label current while visible.
            while !Task.isCancelled {
                permissions.refresh()
                engine.retryIfNeeded()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: Status

    private var statusCard: some View {
        KSCard(footer: "Plays your switch on every keystroke, in any app. It pauses by itself during Clean Keyboard, and macOS keeps password fields silent.") {
            HStack(spacing: 12) {
                KSIcon(symbol: engine.isEnabled ? "keyboard.fill" : "keyboard", color: .orange, size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text("Keyboard Sounds")
                            .font(.system(size: 14, weight: .semibold))
                        StatusPill(engine: engine)
                    }
                    Text("\(engine.selectedPack.name) · \(engine.selectedPack.feelLabel)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 10)
                Toggle("Keyboard Sounds", isOn: $engine.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)

            if engine.needsAccessibility {
                KSDivider(inset: 14)
                KSNotice(
                    symbol: "exclamationmark.triangle.fill",
                    color: .orange,
                    text: "Pocketknife needs Accessibility access to hear keystrokes in other apps. Sounds start by themselves once it's allowed."
                ) {
                    Button(permissions.status(.accessibility) == .notDetermined ? "Grant Access…" : "Open Privacy Settings") {
                        Task { await permissions.request(.accessibility) }
                    }
                    .buttonStyle(KSChipStyle(isSelected: true))
                }
            }

            if engine.isEnabled && engine.isOutputBluetooth {
                KSDivider(inset: 14)
                KSNotice(
                    symbol: "headphones",
                    color: .blue,
                    text: "Bluetooth audio adds about 100–200 ms of delay, so clicks trail your typing. Built-in speakers and wired headphones play instantly."
                ) {
                    EmptyView()
                }
            }

            KSDivider(inset: 14)
            KSRow(symbol: "command", color: .gray, title: "Toggle shortcut", detail: "Turn sounds on or off from anywhere.") {
                KeyboardShortcuts.Recorder(for: .keyboardSounds)
            }
        }
    }

    // MARK: Switch

    private var switchCard: some View {
        let packs = filter.map { profile in KeyboardSoundPack.all.filter { $0.profile == profile } } ?? KeyboardSoundPack.all

        return KSCard(
            title: "Switch",
            footer: "Click a switch to pick it and hear a short phrase. Recordings from Mechvibes (CC BY 4.0) and MechSim / button-sounds (MIT)."
        ) {
            HStack(spacing: 6) {
                Button("All") { filter = nil }
                    .buttonStyle(KSChipStyle(isSelected: filter == nil))
                ForEach(SwitchAcousticProfile.allCases) { profile in
                    Button(profile.title) {
                        filter = (filter == profile) ? nil : profile
                    }
                    .buttonStyle(KSChipStyle(isSelected: filter == profile, tint: profile.color))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                spacing: 10
            ) {
                ForEach(packs) { pack in
                    SwitchProfileCard(pack: pack, isSelected: engine.selectedPackID == pack.id) {
                        engine.auditionPack(pack)
                    }
                }
            }
            .padding(14)
        }
    }

    // MARK: Sound

    private var soundCard: some View {
        KSCard(title: "Sound", footer: engine.room.detail) {
            KSSliderRow(
                symbol: volumeSymbol,
                color: .blue,
                title: "Volume",
                detail: engine.volume > 1.001 ? "Above 100% a soft limiter keeps peaks from clipping." : nil,
                value: $engine.volume,
                range: 0...1.5,
                step: 0.01,
                defaultValue: KeyboardSoundEngine.Defaults.volume,
                display: percent(engine.volume),
                valueColor: engine.volume > 1.001 ? .orange : .primary
            )

            KSDivider()

            KSSliderRow(
                symbol: "tuningfork",
                color: .purple,
                title: "Pitch",
                detail: "Lower for heavier, deeper keys. Higher for lighter, snappier ones.",
                value: $engine.pitch,
                range: -4...4,
                step: 0.5,
                defaultValue: KeyboardSoundEngine.Defaults.pitch,
                display: semitones(engine.pitch)
            )

            KSDivider()

            KSRow(symbol: "arrow.up.to.line", color: .teal, title: "Key-up sounds", detail: "The lighter spring return when you lift a key.") {
                Toggle("Key-up sounds", isOn: $engine.keyUpEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            if engine.keyUpEnabled {
                KSInlineSlider(
                    title: "Release level",
                    value: $engine.keyUpVolume,
                    range: 0.1...1,
                    step: 0.05,
                    display: percent(engine.keyUpVolume)
                )
            }

            KSDivider()

            KSRow(symbol: "building.columns.fill", color: .brown, title: "Room") {
                Picker("Room", selection: $engine.room) {
                    ForEach(KeyboardRoom.allCases) { room in
                        Text(room.title).tag(room)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 230)
            }
            if engine.room != .off {
                KSInlineSlider(
                    title: "Amount",
                    value: $engine.roomAmount,
                    range: 0...1,
                    step: 0.01,
                    display: percent(engine.roomAmount)
                )
            }
        }
    }

    private var volumeSymbol: String {
        if engine.volume < 0.01 { return "speaker.slash.fill" }
        if engine.volume < 0.45 { return "speaker.wave.1.fill" }
        if engine.volume < 0.95 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    // MARK: Tone

    private var toneCard: some View {
        KSCard(
            title: "Tone",
            footer: "Drag the dots on the curve or use the sliders. Bass and Body add desk-mat thock; Presence and Air bring out the click."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(KeyboardSoundEQPreset.selectable) { preset in
                                Button(preset.title) { engine.eqPreset = preset }
                                    .buttonStyle(KSChipStyle(isSelected: engine.eqPreset == preset))
                            }
                            if engine.eqPreset == .custom {
                                Text("Custom")
                                    .font(.system(size: 11, weight: .semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .foregroundStyle(.white)
                                    .background(Capsule().fill(Color.accentColor))
                            }
                        }
                    }
                    Button("Reset") { engine.resetTone() }
                        .buttonStyle(.link)
                        .font(.system(size: 11.5))
                        .help("Back to Deep Thock")
                }

                EQCurveEditor(bands: eqBands)
                    .frame(height: 108)

                VStack(spacing: 8) {
                    ForEach(eqBands.indices, id: \.self) { index in
                        EQBandRow(band: eqBands[index])
                    }
                }
            }
            .padding(14)
        }
    }

    private var eqBands: [EQBandModel] {
        [
            EQBandModel(title: "Bass", freq: "105 Hz", color: .indigo, gain: engine.eqBass, binding: $engine.eqBass),
            EQBandModel(title: "Body", freq: "340 Hz", color: .orange, gain: engine.eqBody, binding: $engine.eqBody),
            EQBandModel(title: "Presence", freq: "2.6 kHz", color: .teal, gain: engine.eqPresence, binding: $engine.eqPresence),
            EQBandModel(title: "Air", freq: "7.5 kHz", color: .pink, gain: engine.eqAir, binding: $engine.eqAir),
        ]
    }

    // MARK: Feel

    private var feelCard: some View {
        KSCard(title: "Feel") {
            KSRow(symbol: "square.grid.3x3.fill", color: .indigo, title: "Voicing", detail: engine.voicing.detail) {
                Picker("Voicing", selection: $engine.voicing) {
                    ForEach(KeyboardVoicing.allCases) { voicing in
                        Text(voicing.title).tag(voicing)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 160)
            }

            KSDivider()

            KSSliderRow(
                symbol: "waveform",
                color: .pink,
                title: "Natural variation",
                detail: "Tiny per-stroke changes in pitch and force, so no two presses are identical.",
                value: $engine.humanize,
                range: 0...1,
                defaultValue: KeyboardSoundEngine.Defaults.humanize,
                display: percent(engine.humanize)
            )

            KSDivider()

            KSRow(symbol: "hare.fill", color: .green, title: "Typing dynamics", detail: "Fast bursts land lighter than slow, deliberate presses.") {
                Toggle("Typing dynamics", isOn: $engine.dynamics)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            KSDivider()

            KSSliderRow(
                symbol: "headphones",
                color: .cyan,
                title: "Stereo width",
                detail: "Left-hand keys sound from the left and right-hand keys from the right.",
                value: $engine.stereoWidth,
                range: 0...1,
                defaultValue: KeyboardSoundEngine.Defaults.stereoWidth,
                display: percent(engine.stereoWidth)
            )
        }
    }

    // MARK: Test Pad

    private var testPadCard: some View {
        KSCard(
            title: "Try It",
            footer: engine.isRunning
                ? "Sounds are on, so typing anywhere plays them, including the field above."
                : "Click and hold keys, or type in the field. Works even while sounds are off."
        ) {
            VStack(spacing: 12) {
                MiniKeyboard()
                    .frame(maxWidth: .infinity)

                HStack(spacing: 8) {
                    TextField("Type here to hear \(engine.selectedPack.name)…", text: $testText)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: testText) { oldValue, newValue in
                            playTyping(from: oldValue, to: newValue)
                        }
                    if !testText.isEmpty {
                        Button("Clear") { testText = "" }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11))
                    }
                }
            }
            .padding(14)
        }
    }

    /// Only while the global tap is off; otherwise the tap already plays these keystrokes.
    private func playTyping(from oldValue: String, to newValue: String) {
        guard !engine.isRunning, oldValue != newValue else { return }
        let kind: KeyboardKeyKind
        let pan: Float
        if newValue.count < oldValue.count {
            kind = .backspace
            pan = 0.45
        } else if let last = newValue.last {
            kind = last == " " ? .space : .generic
            pan = last == " " ? 0 : Float.random(in: -0.4...0.4)
        } else {
            return
        }
        engine.playPreview(kind: kind, pan: pan)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(70))
            KeyboardSoundEngine.shared.playPreview(kind: kind, pan: pan, isRelease: true)
        }
    }

    // MARK: Behaviour

    private var behaviourCard: some View {
        KSCard(
            title: "Behaviour",
            footer: "Low-latency output asks your Mac for a smaller audio buffer (about 3 ms). Turn it off if you ever hear crackles."
        ) {
            KSRow(symbol: "speaker.slash.fill", color: .gray, title: "Silent when your Mac is muted") {
                Toggle("Silent when your Mac is muted", isOn: $engine.respectSystemMute)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            KSDivider()
            KSRow(symbol: "record.circle", color: .red, title: "Pause while recording the screen") {
                Toggle("Pause while recording the screen", isOn: $engine.pauseDuringRecording)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            KSDivider()
            KSRow(symbol: "bolt.fill", color: .yellow, title: "Low-latency output") {
                Toggle("Low-latency output", isOn: $engine.lowLatency)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
    }

    private var restoreRow: some View {
        HStack {
            Spacer()
            Button("Restore Defaults") { engine.restoreDefaults() }
                .buttonStyle(.link)
                .font(.system(size: 11.5))
                .help("Resets sound, tone, feel and behaviour. Keeps your switch and shortcut.")
        }
    }
}

// MARK: - Utilities Popover Panel

/// Compact controls for Utilities ▸ Keyboard sounds in the menu bar popover.
struct KeyboardSoundsPanel: View {
    @Bindable private var engine = KeyboardSoundEngine.shared
    private let permissions = Permissions.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PKCard {
                PKCardSection {
                    HStack(spacing: 9) {
                        KSIcon(symbol: engine.isEnabled ? "keyboard.fill" : "keyboard", color: .orange, size: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Keyboard sounds")
                                .font(.system(size: 12, weight: .semibold))
                            Text(statusLine)
                                .font(.system(size: 10))
                                .foregroundStyle(engine.needsAccessibility ? Color.orange : Color.secondary)
                        }
                        Spacer(minLength: 6)
                        Toggle("Keyboard sounds", isOn: $engine.isEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }

                    if engine.needsAccessibility {
                        Button(permissions.status(.accessibility) == .notDetermined ? "Grant Accessibility…" : "Open Privacy Settings") {
                            Task { await permissions.request(.accessibility) }
                        }
                        .buttonStyle(ChipButtonStyle(isSelected: false))
                    }
                }

                PKDivider()

                PKCardSection("Switch", accessory: {
                    Button {
                        engine.auditionPack(engine.selectedPack)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(PKPressStyle())
                    .foregroundStyle(Color.accentColor)
                    .help("Hear a short phrase")
                }) {
                    HStack(spacing: 4) {
                        StepButton(symbol: "chevron.left", help: "Previous switch") {
                            engine.auditionPack(engine.selectedPack.neighbour(-1))
                        }
                        Picker("Switch", selection: $engine.selectedPackID) {
                            ForEach(KeyboardSoundPack.all) { pack in
                                Text(pack.name).tag(pack.id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        StepButton(symbol: "chevron.right", help: "Next switch") {
                            engine.auditionPack(engine.selectedPack.neighbour(1))
                        }
                    }
                    HStack(spacing: 6) {
                        Text(engine.selectedPack.profile.title)
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(engine.selectedPack.profile.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(engine.selectedPack.profile.color.opacity(0.15), in: Capsule())
                        Text(engine.selectedPack.subtitle)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                PKDivider()

                PKCardSection("Sound") {
                    CompactSliderRow(symbol: "speaker.wave.2.fill", color: .secondary, title: "Volume",
                                     value: $engine.volume, range: 0...1.5, step: 0.02,
                                     display: percent(engine.volume))
                    CompactSliderRow(symbol: "waveform.path.ecg", color: .indigo, title: "Bass",
                                     value: $engine.eqBass, range: -12...12, step: 0.5,
                                     display: formatDB(engine.eqBass))
                    CompactSliderRow(symbol: "tuningfork", color: .purple, title: "Pitch",
                                     value: $engine.pitch, range: -4...4, step: 0.5,
                                     display: semitones(engine.pitch))
                }

                PKDivider()

                PKCardSection("Tone") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(KeyboardSoundEQPreset.selectable) { preset in
                                Button(preset.title) { engine.eqPreset = preset }
                                    .buttonStyle(KSChipStyle(isSelected: engine.eqPreset == preset, compact: true))
                            }
                        }
                    }
                }

                PKDivider()

                PKCardSection {
                    HStack(spacing: 8) {
                        Toggle("Key-up", isOn: $engine.keyUpEnabled)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11))
                        Spacer(minLength: 4)
                        Picker("Room", selection: $engine.room) {
                            ForEach(KeyboardRoom.allCases) { room in
                                Text(room.title).tag(room)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.mini)
                        .frame(maxWidth: 180)
                        .help("Room")
                    }
                }
            }

            Button {
                PocketknifeHost.dismissPopover()
                PocketknifeHost.openSettings(.keyboardSounds)
            } label: {
                HStack {
                    Label("Tone, Feel & Test Pad…", systemImage: "slider.horizontal.3")
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .panelCard(cornerRadius: 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(PKPressStyle())
        }
        .pkAccent()
        .task {
            while !Task.isCancelled {
                permissions.refresh()
                engine.retryIfNeeded()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var statusLine: String {
        if !engine.isEnabled { return "Off · \(engine.selectedPack.name)" }
        if engine.needsAccessibility { return "Needs Accessibility access" }
        if engine.isOutputBluetooth { return "\(engine.selectedPack.name) · Bluetooth adds delay" }
        return "\(engine.selectedPack.name) · on"
    }
}

/// One-row card at the bottom of the Audio tab.
struct KeyboardSoundsAudioCard: View {
    @Bindable private var engine = KeyboardSoundEngine.shared

    var body: some View {
        PKCard {
            PKCardSection {
                HStack(spacing: 9) {
                    KSIcon(symbol: engine.isEnabled ? "keyboard.fill" : "keyboard", color: .orange, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Keyboard Sounds")
                            .font(.system(size: 12, weight: .semibold))
                        Text(engine.isEnabled ? "\(engine.selectedPack.name) · \(percent(engine.volume))" : engine.selectedPack.name)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button {
                        PocketknifeHost.dismissPopover()
                        PocketknifeHost.openSettings(.keyboardSounds)
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PKPressStyle())
                    .help("Keyboard Sounds settings")

                    Toggle("Keyboard Sounds", isOn: $engine.isEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
            }
        }
    }
}

// MARK: - Switch Card

private struct SwitchProfileCard: View {
    let pack: KeyboardSoundPack
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(pack.profile.title)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(pack.profile.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(pack.profile.color.opacity(0.15), in: Capsule())
                    Text(pack.feelLabel)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : (hovering ? "play.circle.fill" : "play.circle"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(hovering ? 1 : 0.55))
                }

                Text(pack.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)

                Text(pack.subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(11)
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
            .background(
                shape.fill(isSelected
                           ? Color.accentColor.opacity(scheme == .dark ? 0.16 : 0.10)
                           : Color.primary.opacity(hovering ? 0.06 : 0.03))
            )
            .overlay(
                shape.strokeBorder(
                    isSelected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.08),
                    lineWidth: isSelected ? 1.2 : 0.7
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(PKPressStyle())
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        .animation(PKMotion.hover, value: hovering)
        .help("\(pack.name) · recordings: \(pack.sourceCredit)")
        .accessibilityLabel("\(pack.name), \(pack.profile.title), \(pack.feelLabel)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Equalizer

private struct EQBandModel {
    let title: String
    let freq: String
    let color: Color
    let gain: Double
    let binding: Binding<Double>
}

/// The tone curve. Drag a dot up or down to boost or cut that band.
private struct EQCurveEditor: View {
    let bands: [EQBandModel]
    @State private var activeBand: Int?
    @Environment(\.colorScheme) private var scheme

    private static let xs: [CGFloat] = [0.08, 0.36, 0.64, 0.92]
    private static let topInset: CGFloat = 10
    private static let bottomInset: CGFloat = 20

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        GeometryReader { geo in
            let size = geo.size
            Canvas { context, canvasSize in
                draw(in: &context, size: canvasSize)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let index = activeBand ?? nearestBand(to: drag.startLocation.x / max(size.width, 1))
                        activeBand = index
                        bands[index].binding.wrappedValue = gain(atY: drag.location.y, height: size.height)
                    }
                    .onEnded { _ in activeBand = nil }
            )
        }
        .background(shape.fill(Color.primary.opacity(scheme == .dark ? 0.05 : 0.035)))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.7))
        .clipShape(shape)
        .help("Drag a dot up or down to boost or cut that band")
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        guard bands.count == Self.xs.count else { return }
        let plotBottom = size.height - Self.bottomInset

        for db in [-6.0, 0.0, 6.0] {
            var line = Path()
            let y = yPos(db, height: size.height)
            line.move(to: CGPoint(x: 0, y: y))
            line.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(
                line,
                with: .color(.primary.opacity(db == 0 ? 0.16 : 0.06)),
                style: StrokeStyle(lineWidth: 1, dash: db == 0 ? [3, 3] : [])
            )
        }

        let points = bands.indices.map { index in
            CGPoint(x: size.width * Self.xs[index], y: yPos(bands[index].gain, height: size.height))
        }
        let curve = smoothCurve(through: points, width: size.width)

        var fill = curve
        fill.addLine(to: CGPoint(x: size.width, y: plotBottom))
        fill.addLine(to: CGPoint(x: 0, y: plotBottom))
        fill.closeSubpath()
        context.fill(
            fill,
            with: .linearGradient(
                Gradient(colors: [Color.accentColor.opacity(0.28), Color.accentColor.opacity(0.02)]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: plotBottom)
            )
        )
        context.stroke(curve, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

        for (index, point) in points.enumerated() {
            let radius: CGFloat = activeBand == index ? 6.5 : 4.5
            let dot = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
            context.fill(dot, with: .color(bands[index].color))
            context.stroke(dot, with: .color(.white.opacity(0.9)), lineWidth: 1.2)
            context.draw(
                Text(bands[index].freq)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(.secondary),
                at: CGPoint(x: point.x, y: size.height - 9)
            )
        }
    }

    private func plotHeight(_ height: CGFloat) -> CGFloat {
        max(1, height - Self.topInset - Self.bottomInset)
    }

    private func yPos(_ db: Double, height: CGFloat) -> CGFloat {
        Self.topInset + CGFloat((12 - db) / 24) * plotHeight(height)
    }

    private func gain(atY y: CGFloat, height: CGFloat) -> Double {
        let db = 12 - Double((y - Self.topInset) / plotHeight(height)) * 24
        return (min(max(db, -12), 12) * 2).rounded() / 2
    }

    private func nearestBand(to fraction: CGFloat) -> Int {
        var best = 0
        for index in Self.xs.indices where abs(Self.xs[index] - fraction) < abs(Self.xs[best] - fraction) {
            best = index
        }
        return best
    }

    private func smoothCurve(through points: [CGPoint], width: CGFloat) -> Path {
        var path = Path()
        guard let first = points.first, let last = points.last else { return path }
        path.move(to: CGPoint(x: 0, y: first.y))
        path.addLine(to: first)
        for index in 0..<(points.count - 1) {
            let p0 = points[index]
            let p1 = points[index + 1]
            let midX = (p0.x + p1.x) / 2
            path.addCurve(to: p1, control1: CGPoint(x: midX, y: p0.y), control2: CGPoint(x: midX, y: p1.y))
        }
        path.addLine(to: CGPoint(x: width, y: last.y))
        return path
    }
}

private struct EQBandRow: View {
    let band: EQBandModel

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(band.color)
                .frame(width: 7, height: 7)
            Text(band.title)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 60, alignment: .leading)
            Text(band.freq)
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .frame(width: 46, alignment: .leading)
            Slider(value: band.binding, in: -12...12, step: 0.5)
                .controlSize(.mini)
                .tint(band.color)
            Text(formatDB(band.gain))
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(abs(band.gain) < 0.2 ? Color.secondary : band.color)
                .frame(width: 56, alignment: .trailing)
                .onTapGesture(count: 2) { band.binding.wrappedValue = 0 }
                .help("Double-click to set to 0 dB")
        }
    }
}

// MARK: - Test Pad

private struct PadKeyModel: Identifiable {
    let label: String
    let keyCode: UInt16
    let width: CGFloat

    init(_ label: String, _ keyCode: UInt16, _ width: CGFloat = 1) {
        self.label = label
        self.keyCode = keyCode
        self.width = width
    }

    var id: UInt16 { keyCode }
}

/// A small playable Mac keyboard: each key sounds on press and again on release.
private struct MiniKeyboard: View {
    private let unit: CGFloat = 31
    private let gap: CGFloat = 5

    private static let rows: [[PadKeyModel]] = [
        [.init("esc", 53, 1.25), .init("Q", 12), .init("W", 13), .init("E", 14), .init("R", 15), .init("T", 17),
         .init("Y", 16), .init("U", 32), .init("I", 34), .init("O", 31), .init("P", 35), .init("⌫", 51, 1.5)],
        [.init("⇪", 57, 1.5), .init("A", 0), .init("S", 1), .init("D", 2), .init("F", 3), .init("G", 5),
         .init("H", 4), .init("J", 38), .init("K", 40), .init("L", 37), .init("return", 36, 1.75)],
        [.init("⇧", 56, 2), .init("Z", 6), .init("X", 7), .init("C", 8), .init("V", 9), .init("B", 11),
         .init("N", 45), .init("M", 46), .init(",", 43), .init(".", 47), .init("⇧", 60, 2.25)],
        [.init("⌥", 58, 1.25), .init("⌘", 55, 1.5), .init("space", 49, 5.5), .init("⌘", 54, 1.5), .init("⌥", 61, 1.25)],
    ]

    var body: some View {
        VStack(spacing: gap) {
            ForEach(Self.rows.indices, id: \.self) { row in
                HStack(spacing: gap) {
                    ForEach(Self.rows[row]) { key in
                        PadKey(key: key, width: key.width * unit + (key.width - 1) * gap)
                    }
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }
}

private struct PadKey: View {
    let key: PadKeyModel
    let width: CGFloat
    @State private var isDown = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Text(key.label)
            .font(.system(size: key.label.count > 1 ? 10 : 12, weight: .medium, design: .rounded))
            .foregroundStyle(isDown ? Color.accentColor : Color.primary.opacity(0.8))
            .frame(width: width, height: 30)
            .background(shape.fill(isDown
                                   ? Color.accentColor.opacity(0.22)
                                   : Color.primary.opacity(scheme == .dark ? 0.10 : 0.055)))
            .overlay(shape.strokeBorder(isDown ? Color.accentColor.opacity(0.8) : Color.primary.opacity(0.14), lineWidth: 0.8))
            .shadow(color: .black.opacity(isDown ? 0 : 0.14), radius: 0, y: isDown ? 0 : 1.5)
            .offset(y: isDown ? 1.5 : 0)
            .contentShape(shape)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isDown else { return }
                        isDown = true
                        play(isRelease: false)
                    }
                    .onEnded { _ in
                        isDown = false
                        play(isRelease: true)
                    }
            )
            .animation(.easeOut(duration: 0.06), value: isDown)
            .accessibilityElement()
            .accessibilityLabel(key.label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                play(isRelease: false)
                play(isRelease: true)
            }
    }

    private func play(isRelease: Bool) {
        KeyboardSoundEngine.shared.playPreview(
            kind: KeyboardKeyMap.kind(for: key.keyCode),
            keyCode: key.keyCode,
            pan: KeyboardKeyMap.pan(for: key.keyCode),
            isRelease: isRelease
        )
    }
}

// MARK: - Building Blocks

private struct StatusPill: View {
    let engine: KeyboardSoundEngine

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private var text: String {
        if !engine.isEnabled { return "Off" }
        if engine.needsAccessibility { return "Needs Access" }
        if engine.isRunning { return "Listening" }
        return "Starting"
    }

    private var color: Color {
        if !engine.isEnabled { return .secondary }
        if engine.needsAccessibility { return .orange }
        if engine.isRunning { return .green }
        return .orange
    }
}

/// Capsule chip with real horizontal padding (works inside scroll views and plain HStacks).
private struct KSChipStyle: ButtonStyle {
    var isSelected: Bool
    var tint: Color? = nil
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = isSelected
            ? (tint ?? Color.accentColor)
            : Color.primary.opacity(configuration.isPressed ? 0.15 : 0.08)
        return configuration.label
            .font(.system(size: compact ? 10.5 : 11, weight: isSelected ? .semibold : .regular))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, compact ? 8 : 10)
            .padding(.vertical, compact ? 4 : 5)
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
    }
}

private struct KSCard<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color.primary.opacity(scheme == .dark ? 0.05 : 0.035)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7))
            if let footer {
                Text(footer)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// Icon, title and detail on the left; a control on the right.
private struct KSRow<Accessory: View>: View {
    let symbol: String
    let color: Color
    let title: String
    var detail: String? = nil
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 12) {
            KSIcon(symbol: symbol, color: color, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

/// Icon + title + value on one line with the slider underneath. Double-click the value to reset.
private struct KSSliderRow: View {
    let symbol: String
    let color: Color
    let title: String
    var detail: String? = nil
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.01
    var defaultValue: Double? = nil
    let display: String
    var valueColor: Color = .primary

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            KSIcon(symbol: symbol, color: color, size: 28)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.system(size: 13))
                    Spacer()
                    Text(display)
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(valueColor)
                        .onTapGesture(count: 2) {
                            if let defaultValue { value = defaultValue }
                        }
                        .help(defaultValue == nil ? "" : "Double-click to reset")
                }
                Slider(value: $value, in: range, step: step)
                    .controlSize(.small)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

/// A secondary slider indented under the row it belongs to.
private struct KSInlineSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.01
    let display: String

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 92, alignment: .leading)
            Slider(value: $value, in: range, step: step)
                .controlSize(.mini)
            Text(display)
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .frame(width: 40, alignment: .trailing)
        }
        .padding(.leading, 54)
        .padding(.trailing, 14)
        .padding(.bottom, 11)
    }
}

private struct KSNotice<Accessory: View>: View {
    let symbol: String
    let color: Color
    let text: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 8) {
                Text(text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                accessory
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

/// Compact slider row for the popover.
private struct CompactSliderRow: View {
    let symbol: String
    let color: Color
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let display: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 10))
                .foregroundStyle(color)
                .frame(width: 14)
            Text(title)
                .font(.system(size: 11))
                .frame(width: 44, alignment: .leading)
            Slider(value: $value, in: range, step: step)
                .controlSize(.mini)
            Text(display)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .frame(width: 48, alignment: .trailing)
        }
    }
}

private struct StepButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.primary.opacity(0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(PKPressStyle())
        .help(help)
    }
}

private struct KSIcon: View {
    let symbol: String
    var color: Color = .accentColor
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(color.gradient)
            Image(systemName: symbol)
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct KSDivider: View {
    var inset: CGFloat = 54
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.07))
            .frame(height: max(0.7, 1 / displayScale))
            .padding(.leading, inset)
    }
}

// MARK: - Formatting

private func percent(_ value: Double) -> String {
    "\(Int((value * 100).rounded()))%"
}

private func formatDB(_ db: Double) -> String {
    abs(db) < 0.05 ? "0 dB" : String(format: "%+.1f dB", db)
}

private func semitones(_ value: Double) -> String {
    abs(value) < 0.05 ? "0 st" : String(format: "%+.1f st", value)
}
