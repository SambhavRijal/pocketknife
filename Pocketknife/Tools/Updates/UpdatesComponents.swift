import AppKit
import SwiftUI
import PocketknifeKit

// Small views shared by the Homebrew and App Updates panels.

/// A coloured SF Symbol on a tinted rounded square.
struct UpdatesIconTile: View {
    let symbol: String
    var color: Color
    var size: CGFloat = 26

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
    }
}

/// Shown instead of a panel when Homebrew isn't installed. Never installs it; links to brew.sh.
struct BrewMissingCard: View {
    var message = "Homebrew isn't installed. Install it from brew.sh, then come back here."

    var body: some View {
        PKCard {
            PKCardSection {
                HStack(alignment: .top, spacing: 10) {
                    UpdatesIconTile(symbol: "shippingbox.fill", color: .orange, size: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Homebrew not found")
                            .font(.system(size: 13, weight: .semibold))
                        Text(message)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Button {
                    if let url = URL(string: "https://brew.sh") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Install Homebrew", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(ChipButtonStyle(isSelected: true))
            }
        }
    }
}

/// Live output of the running (or last) brew command: a header with status, cancel and
/// collapse controls, and an auto-scrolling monospaced log.
struct BrewLogView: View {
    private let brew = HomebrewManager.shared
    var height: CGFloat = 140

    var body: some View {
        PKCard {
            header
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

            if brew.isLogExpanded {
                PKDivider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(brew.log) { line in
                                Text(line.text)
                                    .font(.system(size: 9.5, weight: weight(line.style), design: .monospaced))
                                    .foregroundStyle(color(line.style))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Color.clear.frame(height: 1).id("log-bottom")
                        }
                        .padding(8)
                        .textSelection(.enabled)
                    }
                    .frame(height: height)
                    .onAppear { proxy.scrollTo("log-bottom", anchor: .bottom) }
                    .onChange(of: brew.log.last?.id) { _, _ in
                        proxy.scrollTo("log-bottom", anchor: .bottom)
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            if let operation = brew.operation {
                ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
                Text(operation.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                let succeeded = brew.lastOperationSucceeded ?? true
                Image(systemName: succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(succeeded ? Color.green : Color.red)
                Text(brew.lastOperationTitle ?? "Log")
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            if brew.isBusy {
                Button("Cancel") { brew.cancelOperation() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.red)
            } else {
                iconButton("doc.on.doc", help: "Copy log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(brew.logText, forType: .string)
                    Toast.shared.show("Log copied", symbol: "doc.on.doc")
                }
                iconButton("xmark", help: "Clear log") { brew.clearLog() }
            }
            iconButton(brew.isLogExpanded ? "chevron.up" : "chevron.down", help: brew.isLogExpanded ? "Hide output" : "Show output") {
                withAnimation(.easeOut(duration: 0.15)) { brew.isLogExpanded.toggle() }
            }
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
        .accessibilityLabel(help)
    }

    private func color(_ style: BrewLogLine.Style) -> Color {
        switch style {
        case .command: return .secondary
        case .heading: return Appearance.shared.accentColor
        case .output: return .primary
        case .warning: return .orange
        case .error: return .red
        case .success: return .green
        }
    }

    private func weight(_ style: BrewLogLine.Style) -> Font.Weight {
        switch style {
        case .heading, .error, .success: return .semibold
        default: return .regular
        }
    }
}

extension View {
    /// Disables and dims (custom button styles such as `ChipButtonStyle` don't dim on their own).
    func updatesDisabled(_ isDisabled: Bool) -> some View {
        disabled(isDisabled).opacity(isDisabled ? 0.45 : 1)
    }
}
