import AppKit
import SwiftUI
import PocketknifeKit

/// The Uninstaller utility: a searchable list of apps; pick one (or drop one here) to see
/// it and its leftovers as a checklist, then move the checked items to the Trash.
struct UninstallerPanel: View {
    private let model = AppUninstaller.shared
    @State private var isDropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let app = model.selectedApp {
                UninstallDetailView(app: app)
            } else {
                UninstallAppListView()
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Appearance.shared.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(Appearance.shared.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        Label("Drop to uninstall", systemImage: "arrow.down.app.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Appearance.shared.accentColor)
                    )
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: \.isFileURL) else { return false }
            return model.selectDropped(url)
        } isTargeted: { isDropTargeted = $0 }
        .onAppear { model.loadApps() }
    }
}

// MARK: - App list

private struct UninstallAppListView: View {
    private let model = AppUninstaller.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if let report = model.lastReport {
                CleanupSummaryCard(
                    title: report.movedCount > 0
                        ? "\(report.appRemoved ? report.appName : "Leftovers") moved to the Trash"
                        : "Nothing was moved",
                    detail: report.movedCount > 0
                        ? "\(report.movedCount) item\(report.movedCount == 1 ? "" : "s"), \(CleanupFS.format(report.movedBytes)). Empty the Trash to free the space."
                        : "See below for why.",
                    failures: report.failures,
                    onDismiss: { model.lastReport = nil }
                )
            }

            if let message = model.dropMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    Text(message)
                        .font(.system(size: 11))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        model.dropMessage = nil
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    }
                    .buttonStyle(PKPressStyle())
                    .foregroundStyle(.secondary)
                }
                .padding(8)
                .panelCard(cornerRadius: 9)
            }

            list
        }
    }

    private var header: some View {
        PKCard {
            PKCardSection {
                HStack(spacing: 10) {
                    CleanupIconTile(symbol: "xmark.app.fill", colors: [.red, .pink])
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Uninstaller")
                            .font(.system(size: 13, weight: .semibold))
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if model.isLoadingApps || model.isSizingApps {
                        ProgressView().controlSize(.small)
                            .help(model.isLoadingApps ? "Finding apps…" : "Measuring app sizes…")
                    } else {
                        Button {
                            model.loadApps(force: true)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.borderless)
                        .help("Rescan apps")
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Search apps", text: Binding(get: { model.searchText }, set: { model.searchText = $0 }))
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !model.searchText.isEmpty {
                        Button {
                            model.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(PKPressStyle())
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .panelCard(cornerRadius: 7)

                Picker("Sort", selection: Binding(get: { model.sortOrder }, set: { model.sortOrder = $0 })) {
                    ForEach(AppUninstaller.SortOrder.allCases) { order in
                        Text(order.title).tag(order)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }
        }
    }

    private var subtitle: String {
        if model.isLoadingApps && model.apps.isEmpty { return "Finding apps…" }
        let total = model.totalAppsSize
        let count = "\(model.apps.count) app\(model.apps.count == 1 ? "" : "s")"
        return total > 0 ? "\(count) · \(CleanupFS.format(total)) · drop an app here" : "\(count) · drop an app here"
    }

    @ViewBuilder
    private var list: some View {
        let apps = model.visibleApps
        if apps.isEmpty && !model.isLoadingApps {
            VStack(spacing: 6) {
                Image(systemName: "app.dashed")
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)
                Text(model.searchText.isEmpty ? "No apps found" : "No apps match “\(model.searchText)”")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .panelCard()
        } else if !apps.isEmpty {
            LazyVStack(spacing: 0) {
                ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                    if index > 0 { PKDivider() }
                    UninstallAppRow(app: app)
                }
            }
            .padding(.vertical, 3)
            .panelCard()
        }
    }
}

private struct UninstallAppRow: View {
    let app: UninstallApp
    private let model = AppUninstaller.shared
    @State private var hovering = false

    var body: some View {
        Button {
            model.select(app)
        } label: {
            HStack(spacing: 9) {
                Image(nsImage: model.icon(for: app))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        if app.isAdminOwned {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8))
                                .foregroundStyle(.orange)
                                .help("Owned by an administrator")
                        }
                        Text(lastUsedText)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                Text(app.size.map(CleanupFS.format) ?? "—")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(app.size == nil ? Color.secondary : Color.primary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.06 : 0))
                    .padding(.horizontal, 3)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PKPressStyle())
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        .help(app.url.path)
        .contextMenu {
            Button("Reveal in Finder") { model.revealInFinder(app.url) }
        }
    }

    private var lastUsedText: String {
        guard let date = app.lastUsed else { return "Never opened" }
        return "Used " + date.formatted(.relative(presentation: .named))
    }
}

// MARK: - Detail / checklist

private struct UninstallDetailView: View {
    let app: UninstallApp
    private let model = AppUninstaller.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                model.closeSelection()
            } label: {
                Label("All Apps", systemImage: "chevron.left")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(PKPressStyle())
            .foregroundStyle(Appearance.shared.accentColor)
            .disabled(model.isWorking)

            appCard

            if model.isScanningLeftovers {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Looking for leftovers in ~/Library…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .panelCard()
            } else {
                checklist
                actionBar
            }
        }
    }

    private var appCard: some View {
        PKCard {
            PKCardSection {
                HStack(spacing: 10) {
                    Image(nsImage: model.icon(for: app))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        Text(app.bundleID)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        HStack(spacing: 5) {
                            if let version = app.version {
                                Text("v\(version)")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            if model.isRunning(app) {
                                PKBadge(text: "Running", color: .green)
                            }
                            if app.isAdminOwned {
                                PKBadge(text: "Admin", color: .orange)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            PKDivider()
            PKCardSection {
                PKStatRow(symbol: "app.fill", color: .blue, title: "App size",
                          value: app.size.map(CleanupFS.format) ?? "—")
                PKStatRow(symbol: "clock.fill", color: .teal, title: "Last used",
                          value: app.lastUsed?.formatted(date: .abbreviated, time: .omitted) ?? "Never")
            }
            if app.isAdminOwned {
                PKDivider()
                PKCardSection {
                    Label("This app belongs to an administrator. Pocketknife won't ask for a password, so the app itself may have to be dragged to the Trash in Finder. Leftovers in your Library can still be removed here.",
                          systemImage: "lock.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var checklist: some View {
        PKCard {
            let kinds = LeftoverKind.allCases.filter { !model.items(of: $0).isEmpty }
            ForEach(Array(kinds.enumerated()), id: \.element.id) { index, kind in
                if index > 0 { PKDivider() }
                UninstallKindSection(kind: kind, items: model.items(of: kind))
            }
            if kinds.count == 1 {
                PKDivider()
                PKCardSection {
                    Label("No leftovers found in ~/Library.", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var actionBar: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Selected")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(model.selectedItems.count) item\(model.selectedItems.count == 1 ? "" : "s") · \(CleanupFS.format(model.selectedBytes))")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
            }

            if model.isWorking {
                PKMeter(fraction: model.workProgress, color: .red)
            }

            HStack(spacing: 6) {
                Button {
                    model.revealInFinder(app.url)
                } label: {
                    Label("Reveal", systemImage: "folder")
                }
                .buttonStyle(ChipButtonStyle(isSelected: false))

                Button {
                    model.moveSelectedToTrash()
                } label: {
                    Label(model.isWorking ? "Moving…" : "Move to Trash", systemImage: "trash")
                }
                .buttonStyle(ChipButtonStyle(isSelected: false, isDestructive: true))
                .disabled(model.selectedItems.isEmpty || model.isWorking)
                .opacity(model.selectedItems.isEmpty ? 0.5 : 1)
            }
        }
        .padding(10)
        .panelCard()
    }
}

private struct UninstallKindSection: View {
    let kind: LeftoverKind
    let items: [UninstallItem]
    private let model = AppUninstaller.shared

    private var allSelected: Bool { items.allSatisfy(\.isSelected) }
    private var total: Int64 { items.reduce(0) { $0 + $1.size } }

    var body: some View {
        PKCardSection {
            HStack(spacing: 7) {
                CleanupCheckbox(isOn: allSelected) {
                    model.setSelected(!allSelected, kind: kind)
                }
                Image(systemName: kind.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(kind.color)
                    .frame(width: 16)
                Text(kind.title)
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer(minLength: 4)
                Text(CleanupFS.format(total))
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if kind != .app {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(items) { item in
                        UninstallItemRow(item: item)
                    }
                }
                .padding(.leading, 25)
            }
        }
    }
}

private struct UninstallItemRow: View {
    let item: UninstallItem
    private let model = AppUninstaller.shared

    var body: some View {
        HStack(spacing: 6) {
            CleanupCheckbox(isOn: item.isSelected) { model.toggle(item) }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.url.lastPathComponent)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !item.isExactMatch {
                    Text("Name match · check it's this app's")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 4)
            Text(CleanupFS.format(item.size))
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
        }
        .help(CleanupFS.displayPath(item.url))
        .contextMenu {
            Button("Reveal in Finder") { model.revealInFinder(item.url) }
        }
    }
}
