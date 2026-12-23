import AppKit
import PocketknifeKit
import SwiftUI

/// "Answer Claude's questions in the island": the switch, what it does, and the lines to copy.
/// Pocketknife never edits Claude Code's settings; the user adds and removes the lines.
struct AskSettingsView: View {
    @Bindable private var settings = IslandSettings.shared

    var body: some View {
        Toggle(isOn: $settings.config.inbox.askInIsland) {
            Text("Answer Claude's questions in the island")
            Text("Claude Code's questions and permission requests show here, even with this activity off. If you don't answer, Claude still asks in its own window.")
        }
        if settings.config.inbox.askInIsland {
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            AskSetupLines()
        }
    }

    /// Why questions wouldn't show although the switch is on.
    private var problem: String? {
        if !settings.config.enabled { return "Turn on the Dynamic Island too, or questions won't show here." }
        if settings.options(.inbox).display == .silent {
            return "Set Appears to something other than Silent, or you won't see questions here."
        }
        if case .unavailable(let why) = AskSource.shared.status { return why }
        return nil
    }
}

/// The setup lines from `AskSource`, to read and copy.
private struct AskSetupLines: View {
    /// Worked out once: building the lines looks for the script in the bundle.
    @State private var lines = AskSource.hookLines

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let lines {
                Text(AskSource.setupText)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                linesBox(lines)
                Button("Copy Setup Lines") { copy(lines) }
                    .controlSize(.small)
            } else {
                Text("A part of this tool is missing. Reinstall it from the Tool Store.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func linesBox(_ lines: String) -> some View {
        ScrollView([.horizontal, .vertical]) {
            Text(lines)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize()
                .padding(8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 130)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        Toast.shared.show("Copied")
    }
}
