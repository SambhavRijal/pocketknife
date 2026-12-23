import AppKit
import SwiftUI
import PocketknifeKit

/// Homebrew manager: installed formulae and casks, search (local + remote), install / upgrade /
/// uninstall, update, cleanup, and the live output of whatever brew is doing.
struct HomebrewPanel: View {
    private let brew = HomebrewManager.shared

    @State private var scope: Scope = .formulae
    @State private var query = ""
    @State private var expandedID: String?
    @State private var confirmingUninstallID: String?
    @State private var showsDependencies = false

    private enum Scope: String, CaseIterable, Identifiable {
        case formulae, casks, outdated
        var id: String { rawValue }
    }

    private let listHeight: CGFloat = 264
    private let compactRowLimit = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if brew.isInstalled {
                searchField
                if trimmedQuery.isEmpty {
                    Picker("Show", selection: $scope) {
                        ForEach(Scope.allCases) { scope in
                            Text(label(for: scope)).tag(scope)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)

                    installedCard
                } else {
                    searchCard
                }
                actionsRow
                if brew.isBusy || !brew.log.isEmpty {
                    BrewLogView()
                }
            } else {
                BrewMissingCard()
            }
        }
        .onAppear { brew.refreshIfNeeded() }
        .onChange(of: query) { _, newValue in
            expandedID = nil
            confirmingUninstallID = nil
            brew.search(newValue)
        }
        .onChange(of: scope) { _, _ in
            expandedID = nil
            confirmingUninstallID = nil
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func label(for scope: Scope) -> String {
        switch scope {
        case .formulae: return "Formulae"
        case .casks: return "Casks"
        case .outdated:
            let count = brew.outdated.count
            return count == 0 ? "Outdated" : "Outdated \(count)"
        }
    }

    // MARK: Search field

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            TextField("Search installed & Homebrew", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if brew.isSearching {
                ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 14, height: 14)
            }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(PKPressStyle())
                .help("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .panelCard(cornerRadius: 8)
    }

    // MARK: Installed list

    private var visiblePackages: [BrewPackage] {
        switch scope {
        case .formulae:
            return brew.packages.filter { $0.kind == .formula && (showsDependencies || $0.installedOnRequest) }
        case .casks:
            return brew.packages.filter { $0.kind == .cask }
        case .outdated:
            return brew.outdated
        }
    }

    private var installedCard: some View {
        let packages = visiblePackages
        return PKCard {
            if brew.packages.isEmpty && (brew.loadState == .loading || brew.loadState == .idle) {
                messageRow(symbol: nil, text: "Loading packages…")
            } else if case .failed(let message) = brew.loadState, brew.packages.isEmpty {
                messageRow(symbol: "exclamationmark.triangle.fill", text: message, color: .orange)
            } else if packages.isEmpty {
                messageRow(symbol: scope == .outdated ? "checkmark.seal.fill" : "shippingbox",
                           text: emptyText,
                           color: scope == .outdated ? .green : .secondary)
            } else {
                rows(packages.count) {
                    ForEach(Array(packages.enumerated()), id: \.element.id) { index, package in
                        if index > 0 { PKDivider() }
                        installedRow(package)
                    }
                }
            }
            PKDivider()
            listFooter
        }
    }

    private var emptyText: String {
        switch scope {
        case .formulae: return "No formulae installed."
        case .casks: return "No casks installed."
        case .outdated: return "Everything is up to date."
        }
    }

    /// Short lists render inline; longer ones scroll in a fixed-height area.
    @ViewBuilder
    private func rows<Content: View>(_ count: Int, @ViewBuilder content: () -> Content) -> some View {
        if count <= compactRowLimit {
            VStack(spacing: 0) { content() }
        } else {
            ScrollView {
                LazyVStack(spacing: 0) { content() }
            }
            .frame(height: listHeight)
        }
    }

    private var listFooter: some View {
        HStack(spacing: 8) {
            if scope == .formulae && trimmedQuery.isEmpty {
                Toggle("Dependencies", isOn: $showsDependencies)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.system(size: 10.5))
                    .help("Also list formulae installed only as dependencies")
            }
            Spacer(minLength: 4)
            if brew.loadState == .loading {
                ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 14, height: 14)
            } else if let lastRefreshed = brew.lastRefreshed {
                (Text("Refreshed ") + Text(lastRefreshed, style: .relative) + Text(" ago"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Button {
                Task { await brew.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .updatesDisabled(brew.loadState == .loading)
            .help("Reload installed packages")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func installedRow(_ package: BrewPackage) -> some View {
        let isExpanded = expandedID == package.id
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(PKMotion.shift) {
                    expandedID = isExpanded ? nil : package.id
                    confirmingUninstallID = nil
                }
            } label: {
                HStack(spacing: 9) {
                    kindIcon(package.kind)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(package.name)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if package.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 8))
                                    .foregroundStyle(.secondary)
                                    .help("Pinned")
                            }
                        }
                        Text(package.desc ?? package.displayName)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    versionLabel(package)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PKPressStyle())

            if isExpanded {
                installedDetails(package)
                    .padding(.leading, 35)
                    .transition(PKMotion.unfoldTransition)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    @ViewBuilder
    private func versionLabel(_ package: BrewPackage) -> some View {
        if package.isOutdated {
            Text("↑ \(package.latestVersion ?? "new")")
                .font(.system(size: 9.5, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(.orange)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.16), in: Capsule())
                .frame(maxWidth: 96, alignment: .trailing)
                .help("\(package.version) → \(package.latestVersion ?? "newer version")")
        } else {
            Text(package.version)
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 80, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func installedDetails(_ package: BrewPackage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let desc = package.desc, !desc.isEmpty {
                Text(desc)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if package.kind == .cask && package.displayName != package.name {
                PKDetailRow(title: "App", value: package.displayName)
            }
            PKDetailRow(title: "Installed", value: package.version)
            if package.isOutdated, let latest = package.latestVersion {
                PKDetailRow(title: "Latest", value: latest)
            }
            if package.kind == .formula && !package.installedOnRequest {
                Text("Installed as a dependency")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            if confirmingUninstallID == package.id {
                Text("Uninstall \(package.name)?")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.top, 2)
                HStack(spacing: 6) {
                    Button("Cancel") { confirmingUninstallID = nil }
                        .buttonStyle(ChipButtonStyle(isSelected: false))
                    Button("Uninstall") {
                        confirmingUninstallID = nil
                        expandedID = nil
                        brew.uninstall(package)
                    }
                    .buttonStyle(ChipButtonStyle(isSelected: false, isDestructive: true))
                }
                .updatesDisabled(brew.isBusy)
            } else {
                HStack(spacing: 6) {
                    if package.isOutdated {
                        Button { brew.upgrade(package) } label: {
                            Label("Upgrade", systemImage: "arrow.up.circle")
                        }
                        .buttonStyle(ChipButtonStyle(isSelected: true))
                    }
                    Button("Uninstall…") {
                        withAnimation(PKMotion.shift) { confirmingUninstallID = package.id }
                    }
                    .buttonStyle(ChipButtonStyle(isSelected: false, isDestructive: true))
                    homepageButton(package.homepage)
                }
                .updatesDisabled(brew.isBusy)
                .padding(.top, 2)
            }
        }
    }

    // MARK: Search results

    private var localMatches: [BrewPackage] {
        let q = trimmedQuery
        return brew.packages.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.displayName.localizedCaseInsensitiveContains(q)
        }
    }

    private var remoteMatches: [BrewSearchResult] {
        let installed = brew.installedIDs
        return brew.searchResults.filter { !installed.contains($0.id) }
    }

    private var searchCard: some View {
        let local = localMatches
        let remote = remoteMatches
        let waitingForRemote = brew.isSearching || brew.searchedQuery != trimmedQuery
        return PKCard {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !local.isEmpty {
                        sectionTitle("Installed")
                        ForEach(Array(local.enumerated()), id: \.element.id) { index, package in
                            if index > 0 { PKDivider() }
                            installedRow(package)
                        }
                    }

                    sectionTitle("Homebrew")
                    if trimmedQuery.count < 2 {
                        messageRow(symbol: "character.cursor.ibeam", text: "Type at least 2 characters.")
                    } else if waitingForRemote && remote.isEmpty {
                        messageRow(symbol: nil, text: "Searching Homebrew…")
                    } else if remote.isEmpty {
                        messageRow(symbol: "magnifyingglass", text: "No other formulae or casks match.")
                    } else {
                        ForEach(Array(remote.enumerated()), id: \.element.id) { index, result in
                            if index > 0 { PKDivider() }
                            remoteRow(result)
                        }
                    }
                }
            }
            .frame(height: listHeight)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 2)
    }

    private func remoteRow(_ result: BrewSearchResult) -> some View {
        let isExpanded = expandedID == result.id
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(PKMotion.shift) {
                    expandedID = isExpanded ? nil : result.id
                    confirmingUninstallID = nil
                }
                if !isExpanded { brew.loadDetails(for: result) }
            } label: {
                HStack(spacing: 9) {
                    kindIcon(result.kind)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(result.name)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(brew.details[result.id]?.desc ?? (result.kind == .formula ? "Formula" : "Cask"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PKPressStyle())

            if isExpanded {
                remoteDetails(result)
                    .padding(.leading, 35)
                    .transition(PKMotion.unfoldTransition)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    @ViewBuilder
    private func remoteDetails(_ result: BrewSearchResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let package = brew.details[result.id] {
                if let desc = package.desc, !desc.isEmpty {
                    Text(desc)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if package.kind == .cask && package.displayName != package.name {
                    PKDetailRow(title: "App", value: package.displayName)
                }
                PKDetailRow(title: "Version", value: package.latestVersion ?? package.version)
                HStack(spacing: 6) {
                    if package.isInstalled {
                        Text("Installed")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.green)
                            .frame(maxWidth: .infinity)
                    } else {
                        Button { brew.install(result.kind, result.name) } label: {
                            Label("Install", systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(ChipButtonStyle(isSelected: true))
                    }
                    homepageButton(package.homepage)
                }
                .updatesDisabled(brew.isBusy)
                .padding(.top, 2)
            } else if let error = brew.detailErrors[result.id] {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 14, height: 14)
                    Text("Loading details…")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Actions

    private var actionsRow: some View {
        let outdatedCount = brew.outdated.count
        return HStack(spacing: 6) {
            Button { brew.update() } label: {
                Label("Update", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(ChipButtonStyle(isSelected: false))
            .help("brew update: fetch the newest package list")

            Button { brew.upgradeAll() } label: {
                Label(outdatedCount == 0 ? "Upgrade" : "Upgrade \(outdatedCount)", systemImage: "arrow.up.circle")
            }
            .buttonStyle(ChipButtonStyle(isSelected: outdatedCount > 0))
            .updatesDisabled(outdatedCount == 0)
            .help("brew upgrade: upgrade every outdated package")

            Button { brew.cleanup() } label: {
                Label("Cleanup", systemImage: "trash")
            }
            .buttonStyle(ChipButtonStyle(isSelected: false))
            .help("brew cleanup: remove old versions and cached downloads")
        }
        .updatesDisabled(brew.isBusy)
    }

    // MARK: Pieces

    private func kindIcon(_ kind: BrewPackage.Kind) -> some View {
        UpdatesIconTile(symbol: kind == .formula ? "terminal.fill" : "macwindow",
                        color: kind == .formula ? .orange : .purple)
    }

    @ViewBuilder
    private func homepageButton(_ homepage: String?) -> some View {
        if let homepage, let url = URL(string: homepage) {
            Button {
                NSWorkspace.shared.open(url)
            } label: {
                Label("Website", systemImage: "safari")
            }
            .buttonStyle(ChipButtonStyle(isSelected: false))
            .help(homepage)
        }
    }

    private func messageRow(symbol: String?, text: String, color: Color = .secondary) -> some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(color)
            } else {
                ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 14, height: 14)
            }
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
    }
}
