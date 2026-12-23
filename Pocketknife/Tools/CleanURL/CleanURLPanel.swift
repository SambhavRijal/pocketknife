import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

/// Drill-in body for Clean URL in the popover's Utilities tab.
struct CleanURLPanel: View {
    private let service = CleanURLService.shared

    @State private var input = ""
    @State private var manualResult: URLCleaner.Result?
    @State private var manualError = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PKCard {
                PKCardSection {
                    Toggle(isOn: Binding(get: { service.isAutomatic }, set: { service.isAutomatic = $0 })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Clean copied links automatically")
                                .font(.system(size: 12, weight: .medium))
                            Text("Removes trackers as soon as you copy a link.")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)

                    if service.isAutomatic {
                        Toggle("Show a notice when a link is cleaned", isOn: Binding(
                            get: { service.showsToastWhenAutomatic },
                            set: { service.showsToastWhenAutomatic = $0 }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                    }
                }

                PKDivider()

                PKCardSection {
                    Button {
                        service.cleanClipboard()
                    } label: {
                        Label("Clean clipboard link now", systemImage: "wand.and.sparkles")
                    }
                    .buttonStyle(ChipButtonStyle(isSelected: true))
                }
            }

            if let last = service.lastResult {
                PKCard {
                    PKCardSection("Last cleaned", accessory: {
                        PKBadge(text: last.removedCount == 1 ? "1 removed" : "\(last.removedCount) removed", color: .green)
                    }) {
                        CleanURLBeforeAfter(result: last)
                        HStack {
                            if let date = service.lastCleanedAt {
                                Text("\(date, style: .relative) ago")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer()
                            Text("\(service.totalCleaned) cleaned so far")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }
                    }
                }
            }

            PKCard {
                PKCardSection("Paste a link") {
                    HStack(spacing: 6) {
                        TextField("https://…", text: $input)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11))
                            .onSubmit(cleanManual)
                        Button("Clean", action: cleanManual)
                            .controlSize(.small)
                            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if manualError {
                        Label("That doesn't look like a web link.", systemImage: "exclamationmark.triangle")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    } else if let result = manualResult {
                        if result.changed {
                            CleanURLBeforeAfter(result: result, showsBefore: false)
                        } else {
                            Label("Already clean — nothing to remove.", systemImage: "checkmark.seal")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            service.copy(result.cleaned)
                            copied = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                copied = false
                            }
                        } label: {
                            Label(copied ? "Copied" : "Copy clean link", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(ChipButtonStyle(isSelected: false))
                    }
                }
            }

            HStack(spacing: 4) {
                Image(systemName: "keyboard")
                Text("Shortcut:")
                if let shortcut = KeyboardShortcuts.getShortcut(for: .cleanURL) {
                    Text(shortcut.description).fontWeight(.medium)
                } else {
                    Text("none — set one in Settings")
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 4)
        }
        .onChange(of: input) { _, _ in
            manualError = false
            manualResult = nil
        }
    }

    private func cleanManual() {
        let text = input
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let result = service.clean(text: text) {
            manualResult = result
            manualError = false
        } else {
            manualResult = nil
            manualError = true
        }
    }
}

/// Before (struck through) and after for a cleaned link, plus the removed parameter names.
struct CleanURLBeforeAfter: View {
    let result: URLCleaner.Result
    var showsBefore = true

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showsBefore {
                line(symbol: "xmark.circle.fill", color: .red, text: result.original.absoluteString, struck: true)
            }
            line(symbol: "checkmark.circle.fill", color: .green, text: result.cleaned.absoluteString, struck: false)
            if !removedSummary.isEmpty {
                Text(removedSummary)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private var removedSummary: String {
        var parts: [String] = []
        if result.unwrapped { parts.append("redirect") }
        var seen = Set<String>()
        for name in result.removedParameters where seen.insert(name).inserted {
            parts.append(name)
        }
        if result.removedPathSegments > 0 { parts.append("/ref=…") }
        return parts.joined(separator: " · ")
    }

    private func line(symbol: String, color: Color, text: String, struck: Bool) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 10))
                .foregroundStyle(color)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 10.5))
                .strikethrough(struck, color: .secondary)
                .foregroundStyle(struck ? HierarchicalShapeStyle.secondary : HierarchicalShapeStyle.primary)
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }
}

/// A Form pane for Settings: automatic cleaning and the optional shortcut.
struct CleanURLSettingsView: View {
    private let service = CleanURLService.shared

    var body: some View {
        Form {
            Section {
                Toggle("Clean copied links automatically", isOn: Binding(
                    get: { service.isAutomatic },
                    set: { service.isAutomatic = $0 }
                ))
                Toggle("Show a notice when a link is cleaned", isOn: Binding(
                    get: { service.showsToastWhenAutomatic },
                    set: { service.showsToastWhenAutomatic = $0 }
                ))
                .disabled(!service.isAutomatic)
                LabeledContent("Clean clipboard link") {
                    KeyboardShortcuts.Recorder(for: .cleanURL)
                }
            } footer: {
                Text("Removes tracking parameters (utm_…, fbclid, gclid, si, …) and unwraps Google, Facebook and Reddit redirect links. Links copied from password managers are never touched. Short links like t.co can't be expanded offline and are left as they are.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
