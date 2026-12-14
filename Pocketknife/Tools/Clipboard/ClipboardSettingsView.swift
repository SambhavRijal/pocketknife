import AppKit
import KeyboardShortcuts
import SwiftUI
import UniformTypeIdentifiers
import PocketknifeKit

/// Settings ▸ Clipboard.
struct ClipboardSettingsView: View {
    private let history = ClipboardHistory.shared
    private let permissions = Permissions.shared
    @State private var diskUsage: Int64 = 0
    @State private var confirmingClear = false

    var body: some View {
        Form {
            Section {
                Toggle("Keep clipboard history", isOn: Binding(
                    get: { history.isEnabled },
                    set: { history.isEnabled = $0 }
                ))
                Picker("Remember", selection: Binding(get: { history.maxItems }, set: { history.maxItems = $0 })) {
                    ForEach(pickerChoices(ClipboardHistory.maxItemChoices, current: history.maxItems), id: \.self) { count in
                        Text("\(count) items").tag(count)
                    }
                }
                .disabled(!history.isEnabled)
                Toggle("Save images", isOn: Binding(
                    get: { history.savesImages },
                    set: { history.savesImages = $0 }
                ))
                .disabled(!history.isEnabled)
                LabeledContent("Stored") {
                    HStack(spacing: 8) {
                        Text("\(history.items.count) items · \(ByteCountFormatter.string(fromByteCount: diskUsage, countStyle: .file))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button("Show in Finder") {
                            ClipboardStore.ensureDirectories()
                            NSWorkspace.shared.activateFileViewerSelecting([ClipboardStore.directory])
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Text("Clipboard History")
            } footer: {
                Text("Pinned items never expire. Content that password managers mark as concealed or transient is never recorded. History is stored only on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                KeyboardShortcuts.Recorder("Show clipboard history", name: .clipboardHistory)
                    .disabled(!history.isEnabled)
                KeyboardShortcuts.Recorder("Paste as plain text", name: .pastePlainText)
                LabeledContent("Accessibility") {
                    if permissions.isGranted(.accessibility) {
                        PKBadge(text: "Granted", color: .green)
                    } else {
                        HStack(spacing: 8) {
                            PKBadge(text: "Not granted", color: .orange)
                            Button("Grant…") {
                                Task { await permissions.request(.accessibility) }
                            }
                            .controlSize(.small)
                        }
                    }
                }
            } header: {
                Text("Shortcuts")
            } footer: {
                Text("In the history window: ↩ pastes, ⌥↩ pastes as plain text, ⌘1–9 pastes quickly, ⌘P pins, ⌘⌫ deletes. Pasting into other apps needs Accessibility; without it items are copied and you press ⌘V yourself.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                if history.ignoredBundleIDs.isEmpty {
                    Text("No apps ignored")
                        .foregroundStyle(.secondary)
                }
                ForEach(history.ignoredBundleIDs, id: \.self) { bundleID in
                    HStack(spacing: 8) {
                        Image(nsImage: ClipboardAppInfo.icon(for: bundleID) ?? NSWorkspace.shared.icon(for: .application))
                            .resizable()
                            .frame(width: 20, height: 20)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(ClipboardAppInfo.name(for: bundleID))
                            Text(bundleID)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            history.removeIgnoredApp(bundleID)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("Stop ignoring")
                    }
                }
                HStack {
                    Menu("Add Running App") {
                        let apps = runningApps
                        if apps.isEmpty {
                            Text("No other apps open")
                        }
                        ForEach(apps, id: \.processIdentifier) { app in
                            Button(app.localizedName ?? app.bundleIdentifier ?? "App") {
                                if let id = app.bundleIdentifier { history.addIgnoredApp(id) }
                            }
                        }
                    }
                    .fixedSize()
                    Button("Choose App…", action: chooseApps)
                    Spacer()
                    Button("Restore Defaults") {
                        history.ignoredBundleIDs = ClipboardHistory.defaultIgnoredApps
                    }
                    .disabled(history.ignoredBundleIDs == ClipboardHistory.defaultIgnoredApps)
                }
            } header: {
                Text("Ignored Apps")
            } footer: {
                Text("Nothing copied in these apps is added to the history.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Clear clipboard after", selection: Binding(get: { history.autoClearMinutes }, set: { history.autoClearMinutes = $0 })) {
                    ForEach(pickerChoices(ClipboardHistory.autoClearChoices, current: history.autoClearMinutes), id: \.self) { minutes in
                        Text(minutes == 0 ? "Never" : minutes == 1 ? "1 minute" : "\(minutes) minutes").tag(minutes)
                    }
                }
                Toggle("Clear clipboard when the Mac sleeps", isOn: Binding(
                    get: { history.clearsOnSleep },
                    set: { history.clearsOnSleep = $0 }
                ))
                Toggle("Clear clipboard when the screen locks", isOn: Binding(
                    get: { history.clearsOnLock },
                    set: { history.clearsOnLock = $0 }
                ))
            } header: {
                Text("Auto-Clear")
            } footer: {
                Text("Empties the system clipboard so nothing sensitive is left to paste. The history is kept.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Button("Clear Clipboard Now") {
                        history.clearSystemClipboard()
                    }
                    Spacer()
                    Button("Clear History…", role: .destructive) {
                        confirmingClear = true
                    }
                    .disabled(history.items.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            permissions.refresh()
            diskUsage = ClipboardStore.diskUsage()
        }
        .onChange(of: history.items.count) {
            diskUsage = ClipboardStore.diskUsage()
        }
        .confirmationDialog("Clear clipboard history?", isPresented: $confirmingClear) {
            Button("Clear All but Pinned", role: .destructive) {
                history.clearHistory(keepPinned: true)
            }
            if history.pinnedCount > 0 {
                Button("Clear Everything, Including Pinned", role: .destructive) {
                    history.clearHistory(keepPinned: false)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone. What's on the clipboard right now is kept.")
        }
    }

    /// The preset choices, plus the current value if it was set some other way.
    private func pickerChoices(_ choices: [Int], current: Int) -> [Int] {
        choices.contains(current) ? choices : (choices + [current]).sorted()
    }

    private var runningApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !ClipboardHistory.isOwn($0) }
            .filter { app in app.bundleIdentifier.map { !history.ignoredBundleIDs.contains($0) } ?? false }
            .sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
    }

    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.title = "Choose apps to ignore"
        panel.prompt = "Ignore"
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let bundleID = Bundle(url: url)?.bundleIdentifier {
                history.addIgnoredApp(bundleID)
            }
        }
    }
}
