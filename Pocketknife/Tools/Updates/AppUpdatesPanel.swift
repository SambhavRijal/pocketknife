import AppKit
import SwiftUI
import PocketknifeKit

/// App updates from Homebrew casks, the Mac App Store and developers' own (Sparkle) feeds.
struct AppUpdatesPanel: View {
    private let model = AppUpdates.shared
    private let brew = HomebrewManager.shared

    private let listHeight: CGFloat = 264
    private let compactRowLimit = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            summaryCard

            if !model.updates.isEmpty {
                listCard
            }

            if !model.hasMas {
                appStoreCard
            }

            if !model.notes.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(model.notes, id: \.self) { note in
                        Label(note, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                    }
                }
                .padding(.horizontal, 4)
            }

            if !model.managedUpdates.isEmpty {
                Button {
                    model.updateAllManaged()
                } label: {
                    Label("Update all managed (\(model.managedUpdates.count))", systemImage: "arrow.down.circle")
                }
                .buttonStyle(ChipButtonStyle(isSelected: true))
                .updatesDisabled(brew.isBusy)
                .help("Update every Homebrew and App Store app in the list")
            }

            settingsRow

            if brew.isBusy || !brew.log.isEmpty {
                BrewLogView(height: 110)
            }
        }
        .onAppear { model.checkIfNeeded() }
    }

    // MARK: Summary

    private var summaryCard: some View {
        PKCard {
            HStack(spacing: 10) {
                UpdatesIconTile(symbol: "arrow.down.app.fill", color: summaryColor, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(summaryTitle)
                        .font(.system(size: 13, weight: .semibold))
                    Group {
                        if model.isChecking {
                            Text("Checking Homebrew, App Store and app feeds…")
                        } else if let lastChecked = model.lastChecked {
                            Text("Checked ") + Text(lastChecked, style: .relative) + Text(" ago")
                        } else {
                            Text("Not checked yet")
                        }
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 6)
                if model.isChecking {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        Task { await model.check() }
                    } label: {
                        Label("Check now", systemImage: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(UpdatesPillButtonStyle(color: .primary.opacity(0.10), foreground: .primary))
                    .help("Check for updates now")
                }
            }
            .padding(10)
        }
    }

    private var summaryTitle: String {
        if model.isChecking && model.updates.isEmpty { return "Checking for updates" }
        if model.lastChecked == nil && model.updates.isEmpty { return "App Updates" }
        switch model.updates.count {
        case 0: return "Everything is up to date"
        case 1: return "1 update available"
        default: return "\(model.updates.count) updates available"
        }
    }

    private var summaryColor: Color {
        if model.lastChecked != nil && model.updates.isEmpty && !model.isChecking { return .green }
        return .blue
    }

    // MARK: List

    private var listCard: some View {
        let items = model.updates
        return PKCard {
            if items.count <= compactRowLimit {
                VStack(spacing: 0) { rows(items) }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) { rows(items) }
                }
                .frame(height: listHeight)
            }
        }
    }

    @ViewBuilder
    private func rows(_ items: [AppUpdate]) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            if index > 0 { PKDivider() }
            row(item)
        }
    }

    private func row(_ item: AppUpdate) -> some View {
        HStack(spacing: 9) {
            UpdatesAppIcon(url: item.appURL, source: item.source)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    UpdatesSourceBadge(source: item.source)
                }
                HStack(spacing: 3) {
                    Text(item.currentVersion)
                        .foregroundStyle(.secondary)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.tertiary)
                    Text(item.newVersion)
                        .fontWeight(.semibold)
                        .foregroundStyle(.green)
                }
                .font(.system(size: 10))
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
            }
            .help("\(item.name): \(item.currentVersion) → \(item.newVersion) (\(item.source.title))")

            Spacer(minLength: 4)

            if model.updatingIDs.contains(item.id) {
                ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 44)
            } else {
                Button(item.isManaged ? "Update" : "Open") {
                    model.update(item)
                }
                .buttonStyle(UpdatesPillButtonStyle(color: Appearance.shared.accentColor, foreground: .white))
                .updatesDisabled(item.isManaged && brew.isBusy)
                .help(item.isManaged ? "Install \(item.newVersion)" : "Open \(item.name) to update it with its own updater")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .contextMenu {
            if let url = item.appURL {
                Button("Open \(item.name)") {
                    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            if item.source == .appStore {
                Button("Open App Store Updates") { model.openAppStoreUpdates() }
            }
        }
    }

    // MARK: App Store fallback

    private var appStoreCard: some View {
        Button {
            model.openAppStoreUpdates()
        } label: {
            HStack(spacing: 10) {
                UpdatesIconTile(symbol: "bag.fill", color: .blue, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Open App Store updates")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Install the mas CLI to list them here")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(PKPressStyle())
        .panelCard()
        .help("Opens the App Store's Updates page. `brew install mas` lets Pocketknife list and install them.")
    }

    // MARK: Settings

    private var settingsRow: some View {
        HStack {
            Text("Check on launch (once a day)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Toggle("Check on launch", isOn: Binding(
                get: { model.checkOnLaunch },
                set: { model.checkOnLaunch = $0 }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - Pieces

/// "Homebrew" / "App Store" / "Developer" capsule.
struct UpdatesSourceBadge: View {
    let source: AppUpdate.Source

    var body: some View {
        Text(source.title)
            .font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(source.color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(source.color.opacity(0.16), in: Capsule())
    }
}

extension AppUpdate.Source {
    var color: Color {
        switch self {
        case .homebrew: return .orange
        case .appStore: return .blue
        case .developer: return .purple
        }
    }

    var symbol: String {
        switch self {
        case .homebrew: return "shippingbox.fill"
        case .appStore: return "bag.fill"
        case .developer: return "app.badge"
        }
    }
}

/// The app's own icon, or a source-coloured symbol when the bundle wasn't found.
struct UpdatesAppIcon: View {
    let url: URL?
    let source: AppUpdate.Source
    var size: CGFloat = 28

    var body: some View {
        if let url, let icon = UpdatesIconCache.icon(for: url) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            UpdatesIconTile(symbol: source.symbol, color: source.color, size: size - 2)
                .frame(width: size, height: size)
        }
    }
}

@MainActor
enum UpdatesIconCache {
    private static var icons: [String: NSImage] = [:]

    static func icon(for url: URL) -> NSImage? {
        let path = url.path
        if let cached = icons[path] { return cached }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icons[path] = icon
        return icon
    }
}

/// Small filled capsule button ("Update", "Check now").
struct UpdatesPillButtonStyle: ButtonStyle {
    var color: Color
    var foreground: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundStyle(foreground)
            .background(color.opacity(configuration.isPressed ? 0.7 : 1), in: Capsule())
            .contentShape(Capsule())
    }
}
