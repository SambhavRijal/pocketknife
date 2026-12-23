import AppKit
import KeyboardShortcuts
import SwiftUI
import UniformTypeIdentifiers
import PocketknifeKit

/// Settings ▸ Radial Menu: turn it on, choose how it opens, try it in a live
/// preview, and add, remove, reorder and edit its actions.
struct RadialMenuSettingsView: View {
    @Bindable private var controller = RadialMenuController.shared
    private let permissions = Permissions.shared

    @State private var editing: RadialSlotEditTarget?

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $controller.isEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Radial menu")
                        Text("A ring of quick actions that opens around the pointer.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
            }

            triggerSection

            Section("Preview") {
                RadialMenuPreview(slots: controller.slots) { id in
                    editing = RadialSlotEditTarget(id: id)
                }
            }

            RadialLookSection()

            slotsSection
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { target in
            RadialSlotEditor(slotID: target.id)
        }
        .task {
            // Accessibility doesn't notify on change, so poll while visible.
            while !Task.isCancelled {
                permissions.refresh()
                controller.refreshAccessibility()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: - Trigger

    private var triggerSection: some View {
        Section {
            Picker("Open with", selection: $controller.trigger) {
                ForEach(RadialTrigger.allCases) { trigger in
                    Text(trigger.title).tag(trigger)
                }
            }

            if controller.trigger == .mouseButton {
                Picker("Button", selection: $controller.mouseButton) {
                    ForEach(RadialMouseButton.allCases) { button in
                        Text(button.title).tag(button)
                    }
                }

                LabeledContent("Hold for") {
                    HStack(spacing: 8) {
                        Slider(value: $controller.holdDelay, in: RadialMenuController.holdDelayRange, step: 0.05)
                            .frame(maxWidth: 220)
                        Text("\(Int((controller.holdDelay * 1000).rounded())) ms")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .trailing)
                    }
                }

                if controller.needsAccessibility || !permissions.isGranted(.accessibility) {
                    accessibilityRow
                }
            } else {
                LabeledContent("Shortcut") {
                    KeyboardShortcuts.Recorder(for: .radialMenu, onChange: { _ in
                        controller.syncShortcutRegistration()
                    })
                }
            }
        } header: {
            Text("Trigger")
        } footer: {
            Text(controller.trigger == .mouseButton
                 ? "Hold the button, point at an action and let go. Let go in the middle to cancel. A quick click still reaches the app under the pointer. If you let go as soon as the ring appears, it stays open so you can click an action. Esc closes it."
                 : "Hold the shortcut, point at an action and let go. Tap it instead to keep the ring open and click an action. Esc closes it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var accessibilityRow: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Accessibility access needed")
                Text("Pocketknife needs it to notice a mouse button being held. It starts working as soon as access is granted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(permissions.status(.accessibility) == .notDetermined ? "Grant Accessibility…" : "Open Settings") {
                Task { await permissions.request(.accessibility) }
            }
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Slots

    private var slotsSection: some View {
        let count = controller.slots.count
        return Section {
            ForEach(Array(controller.slots.enumerated()), id: \.element.id) { index, slot in
                RadialSlotRow(
                    slot: slot,
                    canMoveUp: index > 0,
                    canMoveDown: index < count - 1,
                    canDelete: count > RadialMenuController.minSlots,
                    onEdit: { editing = RadialSlotEditTarget(id: slot.id) },
                    onMoveUp: { move(index, by: -1) },
                    onMoveDown: { move(index, by: 1) },
                    onDelete: { delete(slot.id) }
                )
            }
            .onMove { offsets, destination in
                controller.slots.move(fromOffsets: offsets, toOffset: destination)
            }

            HStack {
                Button {
                    addSlot()
                } label: {
                    Label("Add Action", systemImage: "plus")
                }
                .disabled(count >= RadialMenuController.maxSlots)
                Spacer()
                Button("Restore Defaults") {
                    controller.slots = RadialSlot.defaults
                }
            }
        } header: {
            HStack {
                Text("Actions")
                Spacer()
                Text("\(count) of \(RadialMenuController.maxSlots)")
                    .foregroundStyle(.secondary)
            }
        } footer: {
            Text("Clockwise from the top, \(RadialMenuController.minSlots)–\(RadialMenuController.maxSlots) actions. Media keys need Accessibility; screenshots need Screen Recording.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func move(_ index: Int, by delta: Int) {
        let target = index + delta
        guard controller.slots.indices.contains(index), controller.slots.indices.contains(target) else { return }
        withAnimation(PKMotion.shift) { controller.slots.swapAt(index, target) }
    }

    private func delete(_ id: UUID) {
        guard controller.slots.count > RadialMenuController.minSlots else { return }
        withAnimation(PKMotion.shift) { controller.slots.removeAll { $0.id == id } }
    }

    private func addSlot() {
        guard controller.slots.count < RadialMenuController.maxSlots else { return }
        let used = Set(controller.slots.filter { $0.kind == .tool }.map(\.tool))
        let tool = ToolID.allCases.first { !used.contains($0.rawValue) } ?? .grabText
        let slot = RadialSlot.tool(tool)
        withAnimation(PKMotion.shift) { controller.slots.append(slot) }
        editing = RadialSlotEditTarget(id: slot.id)
    }
}

/// Which slot the editor sheet is showing.
private struct RadialSlotEditTarget: Identifiable {
    let id: UUID
}

// MARK: - Preview

/// The ring as it looks on screen. Hovering lights the wedges like the real thing;
/// clicking an action edits it, clicking the centre replays the opening animation.
private struct RadialMenuPreview: View {
    let slots: [RadialSlot]
    let onSelect: (UUID) -> Void

    @State private var hovered: Int?
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 10) {
            RadialRingView(slots: slots, highlighted: hovered, spread: appeared || PKMotion.reduceMotion ? 1 : 0.55)
                .padding(18)
                .background(
                    // A stand-in desktop, so "no background" still reads as a ring.
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(colors: [Color.indigo.opacity(0.55), Color.teal.opacity(0.45), Color.orange.opacity(0.35)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .opacity(RadialAppearance.shared.background == .disc ? 0 : 1)
                )
                .scaleEffect(appeared || PKMotion.reduceMotion ? 1 : 0.88)
                .opacity(appeared ? 1 : 0)
                .contentShape(Circle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        hovered = index(at: location)
                    case .ended:
                        hovered = nil
                    }
                }
                .onTapGesture { location in
                    if let index = index(at: location) {
                        onSelect(slots[index].id)
                    } else {
                        replay()
                    }
                }

            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .onAppear { replay() }
    }

    private var caption: String {
        if let hovered, slots.indices.contains(hovered) {
            return "\(slots[hovered].title) · click to edit"
        }
        return "Point at an action to try it. Click one to edit it, or the centre to replay."
    }

    private func index(at location: CGPoint) -> Int? {
        let r = RadialGeometry.radius
        guard let index = RadialGeometry.index(dx: location.x - r, dy: location.y - r, count: slots.count),
              slots.indices.contains(index) else { return nil }
        return index
    }

    private func replay() {
        appeared = false
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            withAnimation(PKMotion.open) {
                appeared = true
            }
        }
    }
}

// MARK: - Rows

private struct RadialSlotRow: View {
    let slot: RadialSlot
    let canMoveUp: Bool
    let canMoveDown: Bool
    let canDelete: Bool
    let onEdit: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            RadialSlotIcon(slot: slot, diameter: 26)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(slot.title)
                    if slot.kind == .shell {
                        Text("Shell")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.15), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text(slot.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button(action: onMoveUp) {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .disabled(!canMoveUp)
            .help("Move earlier (counter-clockwise)")
            Button(action: onMoveDown) {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .disabled(!canMoveDown)
            .help("Move later (clockwise)")
            Button("Edit…", action: onEdit)
                .controlSize(.small)
            Button(action: onDelete) {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(canDelete ? Color.red : Color.secondary)
            }
            .buttonStyle(.borderless)
            .disabled(!canDelete)
            .help(canDelete ? "Remove" : "The ring needs at least \(RadialMenuController.minSlots) actions")
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onEdit)
    }
}

/// A slot's filled round icon, for lists and the editor.
private struct RadialSlotIcon: View {
    let slot: RadialSlot
    let diameter: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(slot.displayColor.gradient)
            Image(systemName: slot.displaySymbol)
                .font(.system(size: diameter * 0.42, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}

// MARK: - Editor

private struct RadialSlotEditor: View {
    let slotID: UUID

    @Environment(\.dismiss) private var dismiss
    private let controller = RadialMenuController.shared

    var body: some View {
        VStack(spacing: 0) {
            if let binding = slotBinding {
                RadialSlotForm(slot: binding)
            } else {
                Text("This action was removed.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 480, height: 600)
    }

    private var slotBinding: Binding<RadialSlot>? {
        let id = slotID
        guard let current = controller.slots.first(where: { $0.id == id }) else { return nil }
        let controller = self.controller
        return Binding(
            get: { controller.slots.first(where: { $0.id == id }) ?? current },
            set: { newValue in
                if let index = controller.slots.firstIndex(where: { $0.id == id }) {
                    controller.slots[index] = newValue
                }
            }
        )
    }
}

private struct RadialSlotForm: View {
    @Binding var slot: RadialSlot

    private static let suggestedSymbols = [
        "star.fill", "heart.fill", "bolt.fill", "flame.fill", "bookmark.fill", "tag.fill",
        "globe", "safari", "envelope.fill", "message.fill", "phone.fill", "video.fill",
        "music.note", "headphones", "mic.fill", "camera.fill", "photo", "scissors",
        "doc.on.clipboard", "folder.fill", "tray.full.fill", "trash.fill", "terminal.fill", "chevron.left.forwardslash.chevron.right",
        "gearshape.fill", "magnifyingglass", "lock.fill", "moon.fill", "sun.max.fill", "lightbulb.fill",
    ]

    var body: some View {
        Form {
            Section {
                HStack {
                    Spacer()
                    RadialSlotIcon(slot: slot, diameter: 54)
                    Spacer()
                }
                .padding(.vertical, 4)

                TextField("Title", text: $slot.title)

                Picker("Action", selection: Binding(get: { slot.kind }, set: { slot.setKind($0) })) {
                    ForEach(RadialActionKind.allCases) { kind in
                        Label(kind.title, systemImage: kind.symbol).tag(kind)
                    }
                }

                actionDetail
            }

            Section("Look") {
                LabeledContent("Symbol") {
                    HStack(spacing: 6) {
                        if !RadialSlot.isValidSymbol(slot.symbol) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .help("Not an SF Symbol name")
                        }
                        TextField("Symbol", text: $slot.symbol, prompt: Text("SF Symbol name"))
                            .labelsHidden()
                            .frame(maxWidth: 220)
                    }
                }

                LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 6), count: 10), spacing: 6) {
                    ForEach(Self.suggestedSymbols, id: \.self) { name in
                        Button {
                            slot.symbol = name
                        } label: {
                            Image(systemName: name)
                                .frame(width: 28, height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(slot.symbol == name ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.05))
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PKPressStyle())
                        .help(name)
                    }
                }
                .frame(maxWidth: .infinity)

                LabeledContent("Colour") {
                    HStack(spacing: 7) {
                        ForEach(RadialColor.allCases) { option in
                            colorSwatch(option)
                        }
                    }
                }

                Button("Reset Title, Symbol & Colour") {
                    slot.resetAppearance()
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Action-specific fields

    @ViewBuilder
    private var actionDetail: some View {
        switch slot.kind {
        case .tool:
            Picker("Tool", selection: Binding(get: { slot.tool }, set: { slot.setTool($0) })) {
                ForEach(ToolID.allCases) { tool in
                    Label(tool.title, systemImage: tool.symbol).tag(tool.rawValue)
                }
                if slot.toolID == nil {
                    Text("Missing tool").tag(slot.tool)
                }
            }

        case .media:
            Picker("Key", selection: Binding(get: { slot.media }, set: { slot.setMedia($0) })) {
                ForEach(RadialMediaKey.allCases) { key in
                    Label(key.title, systemImage: key.symbol).tag(key)
                }
            }

        case .screenshot:
            Picker("Mode", selection: Binding(get: { slot.screenshot }, set: { slot.setScreenshot($0) })) {
                ForEach(RadialScreenshotMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }

        case .openApp:
            LabeledContent("App") {
                HStack(spacing: 8) {
                    if !slot.target.isEmpty {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: slot.target))
                            .resizable()
                            .frame(width: 18, height: 18)
                    }
                    Text(slot.target.isEmpty ? "None" : URL(fileURLWithPath: slot.target).deletingPathExtension().lastPathComponent)
                        .foregroundStyle(slot.target.isEmpty ? Color.secondary : Color.primary)
                    Button("Choose…") { chooseApp() }
                }
            }

        case .openFile:
            LabeledContent("File or folder") {
                HStack(spacing: 8) {
                    Text(slot.target.isEmpty ? "None" : (slot.target as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(slot.target.isEmpty ? Color.secondary : Color.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…") { chooseFile() }
                }
            }

        case .openURL:
            TextField("URL", text: $slot.target, prompt: Text("https://example.com"))

        case .shell:
            TextField("Command", text: $slot.target, prompt: Text("open ~/Downloads"), axis: .vertical)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1...4)
            Label("Runs in zsh as you, with full access to your files. Only add commands you trust.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)

        case .brightness:
            Picker("Display", selection: Binding(get: { slot.target }, set: { slot.setPickedTarget($0) })) {
                Text("Display under the pointer").tag("")
                ForEach(Self.displayNames(including: slot.target), id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            Picker("Does", selection: Binding(get: { slot.brightness }, set: { slot.setBrightness($0) })) {
                ForEach(RadialBrightnessMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            }
            if slot.brightness == .toggleOff {
                Text("Choose it once to black the display out, again to bring back the brightness it had.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .appVolume:
            Picker("App", selection: Binding(get: { slot.target }, set: { slot.setPickedTarget($0) })) {
                Text("Frontmost app").tag("")
                ForEach(Self.audioAppChoices(including: slot.target), id: \.id) { app in
                    Text(app.name).tag(app.id)
                }
            }
            Picker("Does", selection: Binding(get: { slot.appVolume }, set: { slot.setAppVolume($0) })) {
                ForEach(RadialAppVolumeMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            }
            if !PocketknifeHost.isPerAppVolumeSupported() {
                Label("Per-app volume needs macOS 14.2 or later.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    /// Connected displays by name, plus the saved one if it's unplugged right now.
    @MainActor private static func displayNames(including saved: String) -> [String] {
        var names = PocketknifeHost.displays().map(\.name)
        if !saved.isEmpty && !names.contains(saved) { names.append(saved) }
        return names
    }

    /// Apps making sound now, then other open apps, plus the saved one; by bundle ID.
    @MainActor private static func audioAppChoices(including saved: String) -> [RadialAppChoice] {
        var seen = Set<String>()
        var choices: [RadialAppChoice] = []
        for app in PocketknifeHost.audioApps() {
            guard let bundleID = app.bundleID, seen.insert(bundleID).inserted else { continue }
            choices.append(RadialAppChoice(id: bundleID, name: app.name))
        }
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> RadialAppChoice? in
                guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return nil }
                return RadialAppChoice(id: id, name: app.localizedName ?? id)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        for app in running where seen.insert(app.id).inserted {
            choices.append(app)
        }
        if !saved.isEmpty && !seen.contains(saved) {
            choices.append(RadialAppChoice(id: saved, name: RadialSlot.appName(for: saved)))
        }
        return choices
    }

    private func colorSwatch(_ option: RadialColor) -> some View {
        let isSelected = slot.color == option
        return Button {
            slot.color = option
        } label: {
            Group {
                if let color = option.color {
                    Circle().fill(color)
                } else {
                    Circle().fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .red], center: .center))
                }
            }
            .frame(width: 16, height: 16)
            .padding(2)
            .overlay(Circle().strokeBorder(isSelected ? Color.primary.opacity(0.8) : .clear, lineWidth: 1.5))
            .contentShape(Circle())
        }
        .buttonStyle(PKPressStyle())
        .help(option.title)
    }

    // MARK: Pickers

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            slot.setPickedTarget(url.path)
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            slot.setPickedTarget(url.path)
        }
    }
}

// MARK: - Look

/// Settings ▸ Radial Menu ▸ Look: what's behind the buttons, how they're drawn, their size,
/// and which extras show. Every change shows in the preview above straight away.
private struct RadialLookSection: View {
    @Bindable private var look = RadialAppearance.shared

    var body: some View {
        Section {
            Picker("Background", selection: $look.background) {
                ForEach(RadialBackground.allCases) { background in
                    Text(background.title).tag(background)
                }
            }
            .pickerStyle(.segmented)

            Picker("Buttons", selection: $look.buttonStyle) {
                ForEach(RadialButtonStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            .pickerStyle(.segmented)

            LabeledContent("Button size") {
                HStack(spacing: 8) {
                    Slider(value: $look.buttonScale, in: RadialAppearance.buttonScaleRange, step: 0.05)
                        .frame(maxWidth: 220)
                    Text("\(Int((look.buttonScale * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
            }

            Toggle("Highlight the pointed-at wedge", isOn: $look.showsWedge)
                .disabled(look.background == .none)
            Toggle("Show the centre button", isOn: $look.showsCenter)
            Toggle("Show the action's name under the ring", isOn: $look.showsLabel)
        } header: {
            Text("Look")
        } footer: {
            HStack(alignment: .firstTextBaseline) {
                Text(look.background == .none
                     ? "With no background, each button floats on its own frosted circle. Letting go in the middle still cancels."
                     : "Changes show in the preview straight away.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Reset to Default") { look.reset() }
                    .buttonStyle(.link)
                    .font(.caption)
                    .disabled(look.isDefault)
            }
        }
    }
}

/// An app offered in the App volume action's picker.
private struct RadialAppChoice: Identifiable, Hashable {
    let id: String
    let name: String
}
