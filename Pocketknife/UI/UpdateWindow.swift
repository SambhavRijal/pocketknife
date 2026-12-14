import AppKit
import SwiftUI
import PocketknifeKit

/// Owns the software update prompt window so it always opens in front of other apps
/// (even in a Dock-less menu bar app).
@MainActor
final class UpdateWindowController: NSObject, NSWindowDelegate {
    static let shared = UpdateWindowController()

    private var window: NSWindow?

    private override init() {}

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: UpdateWindowView().pkAccent())
            hosting.sizingOptions = [.preferredContentSize]

            let window = NSWindow(contentViewController: hosting)
            window.title = "Software Update"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.level = .floating
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }
}

private struct UpdateWindowView: View {
    private let updater = SelfUpdater.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch updater.state {
            case .available(let release):
                releaseView(release)

            case .downloading(let progress):
                if let release = updater.latestRelease {
                    releaseView(release, progress: progress, statusLabel: "Downloading update…")
                } else {
                    progressOnly("Downloading update…", value: progress)
                }

            case .installing(let status):
                if let release = updater.latestRelease {
                    releaseView(release, progress: nil, statusLabel: status, installing: true)
                } else {
                    progressOnly(status, value: nil)
                }

            case .checking:
                HStack(spacing: 12) {
                    ProgressView().controlSize(.regular)
                    Text("Checking for Pocketknife updates…")
                        .font(.system(size: 13.5, weight: .medium))
                }
                .frame(width: 440, height: 110)

            case .upToDate:
                VStack(alignment: .leading, spacing: 14) {
                    header(
                        title: "Pocketknife is up to date",
                        subtitle: "You’re running the latest version (\(updater.currentVersion)).",
                        badge: nil
                    )
                    HStack {
                        Spacer()
                        Button("OK") { UpdateWindowController.shared.close() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .frame(width: 440)

            case .failed(let message):
                VStack(alignment: .leading, spacing: 14) {
                    header(
                        title: "Update check failed",
                        subtitle: message,
                        badge: nil,
                        isError: true
                    )
                    HStack {
                        if let release = updater.latestRelease {
                            Button("Open Release Page") {
                                NSWorkspace.shared.open(release.pageURL)
                            }
                        }
                        Spacer()
                        Button("Try Again") {
                            Task { await updater.check(userInitiated: true) }
                        }
                        Button("Close") { UpdateWindowController.shared.close() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .frame(width: 440)

            case .idle:
                if let release = updater.availableRelease {
                    releaseView(release)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        header(
                            title: "Pocketknife",
                            subtitle: "Current version \(updater.currentVersion).",
                            badge: nil
                        )
                        HStack {
                            Spacer()
                            Button("Check for Updates") {
                                Task { await updater.check(userInitiated: true) }
                            }
                            .keyboardShortcut(.defaultAction)
                        }
                    }
                    .frame(width: 440)
                }
            }
        }
        .padding(20)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func releaseView(
        _ release: SelfUpdater.Release,
        progress: Double? = nil,
        statusLabel: String? = nil,
        installing: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            header(
                title: "A new version of Pocketknife is available",
                subtitle: "Pocketknife \(release.version) is ready — you have \(updater.currentVersion).",
                badge: releaseDateAndSize(release)
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Release Notes")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        NSWorkspace.shared.open(release.pageURL)
                    } label: {
                        Label("View on GitHub", systemImage: "arrow.up.right.square")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.link)
                }

                ScrollView(.vertical) {
                    ReleaseNotesText(markdown: release.notes)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .frame(width: 460, height: 210)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7)
                )
            }

            if let statusLabel {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        if installing || progress == nil {
                            ProgressView().controlSize(.small)
                        }
                        Text(statusLabel)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let progress {
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(.system(size: 11.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let progress {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                    }
                }
            }

            HStack(spacing: 10) {
                Button("Skip This Version") {
                    updater.skip(release)
                }
                .disabled(updater.isBusy)

                Spacer()

                Button("Later") {
                    UpdateWindowController.shared.close()
                }
                .disabled(updater.isBusy)

                Button("Upgrade & Relaunch") {
                    Task { await updater.install(release) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(updater.isBusy)
            }
        }
        .frame(width: 460)
    }

    private func header(title: String, subtitle: String, badge: String?, isError: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill((isError ? Color.orange : Color.accentColor).gradient)
                Group {
                    if isError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .resizable()
                            .scaledToFit()
                    } else {
                        Image("MenuBarIcon")
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                    }
                }
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
            }
            .frame(width: 52, height: 52)
            .shadow(color: (isError ? Color.orange : Color.accentColor).opacity(0.3), radius: 8, y: 3)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let badge {
                    Text(badge)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 1)
                }
            }
        }
    }

    private func progressOnly(_ label: String, value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label).font(.system(size: 13, weight: .medium))
            if let value {
                ProgressView(value: value).progressViewStyle(.linear)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: 440)
    }

    private func releaseDateAndSize(_ release: SelfUpdater.Release) -> String? {
        var parts: [String] = []
        if let published = release.publishedAt {
            parts.append("Released \(published.formatted(date: .abbreviated, time: .omitted))")
        }
        if let size = release.assetSize, size > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Renders GitHub release markdown line-by-line (headings, bullets, inline emphasis/links).
private struct ReleaseNotesText: View {
    let markdown: String

    private struct Block: Identifiable {
        enum Kind { case heading(String), bullet(String), paragraph(String), spacer }
        let id: Int
        let kind: Kind
    }

    private var blocks: [Block] {
        let lines = markdown.components(separatedBy: .newlines)
        return lines.enumerated().map { index, raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { return Block(id: index, kind: .spacer) }
            if line.hasPrefix("### ") { return Block(id: index, kind: .heading(String(line.dropFirst(4)))) }
            if line.hasPrefix("## ") { return Block(id: index, kind: .heading(String(line.dropFirst(3)))) }
            if line.hasPrefix("# ") { return Block(id: index, kind: .heading(String(line.dropFirst(2)))) }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                return Block(id: index, kind: .bullet(String(line.dropFirst(2))))
            }
            return Block(id: index, kind: .paragraph(line))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(blocks) { block in
                switch block.kind {
                case .spacer:
                    Spacer().frame(height: 3)
                case .heading(let text):
                    inlineMarkdown(text)
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.top, 3)
                case .bullet(let text):
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.secondary)
                        inlineMarkdown(text)
                            .font(.system(size: 12))
                    }
                case .paragraph(let text):
                    inlineMarkdown(text)
                        .font(.system(size: 12))
                }
            }
        }
        .textSelection(.enabled)
    }

    private func inlineMarkdown(_ text: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(text)
    }
}
