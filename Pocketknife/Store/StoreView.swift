import AppKit
import PocketknifeKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings ▸ Tool Store: browse the catalog, install, update and remove tools.
struct StoreView: View {
    private let store = ToolStore.shared
    @State private var query = ""
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case installed = "Installed"
        case updates = "Updates"
        var id: Self { self }
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                toolbar
                if !store.pendingRelaunch.isEmpty { relaunchBanner }
                content
                #if DEBUG
                localBuilds
                #endif
                footnote
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 30)
            .padding(.top, 4)
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .pkAccent()
        .task { await store.refreshCatalog(force: false) }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("Search tools", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
            .frame(maxWidth: 220)

            Picker("Show", selection: $filter) {
                ForEach(Filter.allCases) { item in
                    if item == .updates && store.updateCount > 0 {
                        Text("Updates (\(store.updateCount))").tag(item)
                    } else {
                        Text(item.rawValue).tag(item)
                    }
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 250)

            Spacer(minLength: 0)

            Menu {
                Button("Check for New Tools") { Task { await store.refreshCatalog() } }
                Button("Install from File…") { chooseFile() }
                Divider()
                Button("Show Installed Tools in Finder") {
                    try? FileManager.default.createDirectory(at: ToolStore.rootURL, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(ToolStore.rootURL)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("More")
        }
    }

    private var relaunchBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("Relaunch to finish")
                    .font(.system(size: 13, weight: .semibold))
                Text("The new version of \(pendingNames) takes over after Pocketknife restarts.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Relaunch") { store.relaunch() }
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.blue.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.blue.opacity(0.3), lineWidth: 0.8))
    }

    private var pendingNames: String {
        let names = store.pendingRelaunch.compactMap { store.installed[$0]?.listing.name }.sorted()
        return names.isEmpty ? "your tools" : ListFormatter.localizedString(byJoining: names)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        let tools = shownTools
        if tools.isEmpty {
            emptyState
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                      alignment: .leading, spacing: 12) {
                ForEach(tools) { tool in
                    StoreCard(tool: tool, store: store)
                }
            }
        }
    }

    private var shownTools: [StoreTool] {
        store.listings.filter { tool in
            let q = query.trimmingCharacters(in: .whitespaces)
            let matches = q.isEmpty
                || tool.name.localizedCaseInsensitiveContains(q)
                || tool.summary.localizedCaseInsensitiveContains(q)
                || (tool.category ?? "").localizedCaseInsensitiveContains(q)
            guard matches else { return false }
            switch filter {
            case .all: return true
            case .installed: return store.installed[tool.id] != nil
            case .updates: return store.status(of: tool) == .updateAvailable
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 10) {
            switch store.catalogState {
            case .loading, .idle:
                ProgressView().controlSize(.small)
                Text("Loading the store…")
            case .failed(let message):
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                Text(message)
                    .multilineTextAlignment(.center)
                Button("Try Again") { Task { await store.refreshCatalog() } }
            case .loaded:
                Image(systemName: filter == .updates ? "checkmark.circle" : "bag")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                Text(emptyMessage)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: 200)
    }

    private var emptyMessage: String {
        if !query.isEmpty { return "No tools match “\(query)”." }
        switch filter {
        case .all: return "No tools in the store yet."
        case .installed: return "You haven't installed any tools yet."
        case .updates: return "Everything is up to date."
        }
    }

    #if DEBUG
    @ViewBuilder
    private var localBuilds: some View {
        let builds = store.localBuilds
        if !builds.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("LOCAL BUILDS · DEBUG ONLY")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.7)
                    .foregroundStyle(.tertiary)
                ForEach(builds, id: \.self) { url in
                    HStack {
                        Image(systemName: "hammer.fill").foregroundStyle(.secondary)
                        Text(url.lastPathComponent).font(.system(size: 12, weight: .medium))
                        Spacer()
                        Button("Install This Build") { Task { await store.installFromFile(url) } }
                            .controlSize(.small)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
                }
            }
        }
    }
    #endif

    private var footnote: some View {
        Text("Tools are made by the Pocketknife developer and checked before they load: each download must match the store's checksum and carry Pocketknife's own signature.")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "Install a Pocketknife Tool"
        panel.allowedContentTypes = [.zip, UTType(filenameExtension: "bundle") ?? .bundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            Task { await store.installFromFile(url) }
        }
    }
}

// MARK: - Card

private struct StoreCard: View {
    let tool: StoreTool
    let store: ToolStore
    @State private var hovering = false
    @State private var expanded = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let status = store.status(of: tool)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(tool.tint.gradient)
                    Image(systemName: tool.symbol)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 42, height: 42)
                .shadow(color: tool.tint.opacity(0.35), radius: 5, y: 2)

                VStack(alignment: .leading, spacing: 3) {
                    Text(tool.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if let category = tool.category {
                            Text(category)
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(tool.tint)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(tool.tint.opacity(0.14), in: Capsule())
                        }
                        Text(meta(status))
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                action(status)
            }

            Text(expanded ? (tool.description ?? tool.summary) : tool.summary)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(expanded ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)

            if tool.description != nil {
                Button(expanded ? "Less" : "More") {
                    withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
            }

            if !tool.permissionList.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 9.5))
                    Text("Needs " + ListFormatter.localizedString(byJoining: tool.permissionList.map(\.title)))
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
            }

            if let phase = store.busy[tool.id] {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(phase.label)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            } else if let error = store.errors[tool.id] {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if store.pendingRelaunch.contains(tool.id) {
                Label("Relaunch to finish", systemImage: "arrow.clockwise")
                    .font(.system(size: 11))
                    .foregroundStyle(.blue)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background(shape.fill(Color.primary.opacity(hovering ? 0.06 : (scheme == .dark ? 0.05 : 0.035))))
        .overlay(shape.strokeBorder(status == .installed ? tool.tint.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 0.8))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private func meta(_ status: ToolStore.Status) -> String {
        var parts = ["v\(store.installed[tool.id]?.version ?? tool.version)"]
        if status == .updateAvailable { parts.append("→ v\(tool.version)") }
        if tool.size > 0 && status != .installed && status != .included {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(tool.size), countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func action(_ status: ToolStore.Status) -> some View {
        let busy = store.busy[tool.id] != nil
        switch status {
        case .notInstalled:
            Button("Install") { Task { await store.install(tool) } }
                .buttonStyle(StorePillStyle(filled: true, tint: tool.tint))
                .disabled(busy)
        case .updateAvailable:
            HStack(spacing: 4) {
                Button("Update") { Task { await store.install(tool) } }
                    .buttonStyle(StorePillStyle(filled: true, tint: tool.tint))
                    .disabled(busy)
                manageMenu
            }
        case .installed:
            HStack(spacing: 4) {
                if let pane = store.settingsPane(for: tool.id) {
                    Button("Open") { PocketknifeHost.openSettings(pane) }
                        .buttonStyle(StorePillStyle(filled: false, tint: tool.tint))
                }
                manageMenu
            }
        case .incompatible:
            Text("Needs newer Pocketknife")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 110, alignment: .trailing)
        case .included:
            Text("Included")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }

    private var manageMenu: some View {
        Menu {
            Button("Remove \(tool.name)", role: .destructive) { confirmRemove() }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Manage")
    }

    private func confirmRemove() {
        let alert = NSAlert()
        alert.messageText = "Remove \(tool.name)?"
        alert.informativeText = "It disappears from Pocketknife now and its files are deleted. Its settings are kept in case you install it again."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn {
            store.remove(tool.id)
        }
    }
}

private struct StorePillStyle: ButtonStyle {
    var filled: Bool
    var tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .foregroundStyle(filled ? Color.white : tint)
            .background(Capsule().fill(filled ? tint : tint.opacity(0.14)))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}
