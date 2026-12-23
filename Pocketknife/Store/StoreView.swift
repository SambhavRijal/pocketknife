import AppKit
import PocketknifeKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings ▸ Tool Store: a storefront of tools, and a detail page for each.
struct StoreView: View {
    private let store = ToolStore.shared
    @State private var query = ""
    @State private var filter: Filter = .all
    @State private var category: String?
    /// The tool whose detail page is open.
    @State private var selectedID: String?
    @AppStorage("store.visited") private var storeVisited = false

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case installed = "Installed"
        case updates = "Updates"
        var id: Self { self }
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 20) {
                if let id = selectedID, let tool = store.listing(id: id) {
                    ToolDetailView(tool: tool, store: store) {
                        withAnimation(PKMotion.shift) { selectedID = nil }
                    }
                    .transition(PKMotion.pageTransition)
                } else {
                    storefront
                        .transition(PKMotion.pageTransition)
                }
            }
            .frame(maxWidth: 700, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(selectedID ?? "storefront") // each page starts scrolled to the top
        .pkAccent()
        .task { await store.refreshCatalog(force: false) }
        .onAppear { storeVisited = true }
    }

    private func open(_ tool: StoreTool) {
        withAnimation(PKMotion.shift) { selectedID = tool.id }
    }

    // MARK: Storefront

    @ViewBuilder
    private var storefront: some View {
        toolbar
        if !store.pendingRelaunch.isEmpty {
            RelaunchBanner(store: store)
        }
        if showsFeatured, let featured {
            FeaturedBanner(tool: featured, store: store) { open(featured) }
        }
        if filter == .all && store.categories.count > 1 {
            categoryChips
        }

        let tools = shownTools
        if tools.isEmpty {
            emptyState
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(sectionTitle)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                          alignment: .leading, spacing: 12) {
                    ForEach(tools) { tool in
                        StoreCard(tool: tool, store: store) { open(tool) }
                    }
                }
            }
        }

        #if DEBUG
        localBuilds
        #endif

        Text("Every tool is made by the Pocketknife developer and checked before it loads: each download must match the store's checksum and carry Pocketknife's own signature.")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("Search tools", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(PKPressStyle())
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
            .frame(maxWidth: 220)

            Picker("Show", selection: $filter.animation(PKMotion.shift)) {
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
            .fixedSize()

            Spacer(minLength: 0)

            if store.catalogState == .loading {
                ProgressView().controlSize(.small)
            }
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

    private var categoryChips: some View {
        HStack(spacing: 6) {
            chip("All", selected: category == nil) { category = nil }
            ForEach(store.categories, id: \.self) { name in
                chip(name, selected: category == name) { category = (category == name) ? nil : name }
            }
            Spacer(minLength: 0)
        }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(0.07)))
                .contentShape(Capsule())
        }
        .buttonStyle(PKPressStyle())
    }

    /// Something worth showing off: the first tool not installed yet, else the first tool.
    private var featured: StoreTool? {
        let candidates = store.listings.filter { $0.isCompatible }
        return candidates.first { store.installed[$0.id] == nil } ?? candidates.first
    }

    private var showsFeatured: Bool {
        filter == .all && query.isEmpty && category == nil && store.listings.count > 1
    }

    private var sectionTitle: String {
        if !query.isEmpty { return "Results" }
        switch filter {
        case .all: return category ?? "All Tools"
        case .installed: return "Installed"
        case .updates: return "Updates"
        }
    }

    private var shownTools: [StoreTool] {
        store.listings.filter { tool in
            let q = query.trimmingCharacters(in: .whitespaces)
            let matches = q.isEmpty
                || tool.name.localizedCaseInsensitiveContains(q)
                || tool.summary.localizedCaseInsensitiveContains(q)
                || (tool.category ?? "").localizedCaseInsensitiveContains(q)
                || (tool.features ?? []).contains { $0.localizedCaseInsensitiveContains(q) }
            guard matches else { return false }
            if let category, filter == .all, tool.category != category { return false }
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
        .frame(maxWidth: .infinity, minHeight: 180)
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
                    let listing = ToolStore.bundledListing(at: url)
                    HStack(spacing: 10) {
                        if let listing {
                            ToolIcon(tool: listing, size: 28)
                        } else {
                            Image(systemName: "hammer.fill").foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(listing?.name ?? url.lastPathComponent)
                                .font(.system(size: 12, weight: .medium))
                            Text("\(url.lastPathComponent) · v\(listing?.version ?? "?")")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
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

// MARK: - Icon

/// A tool's icon: its own image if it ships one, otherwise its symbol on an app-icon squircle.
struct ToolIcon: View {
    let tool: StoreTool
    var size: CGFloat = 52

    var body: some View {
        Group {
            if let url = tool.iconURL {
                RemoteImage(url: url) { symbolIcon }
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous))
            } else {
                symbolIcon
            }
        }
        .frame(width: size, height: size)
        .shadow(color: tool.tint.opacity(0.32), radius: size * 0.1, y: size * 0.04)
        .accessibilityHidden(true)
    }

    private var symbolIcon: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
        return ZStack {
            shape.fill(tool.tint)
            // Light from above, a little depth below, like a macOS app icon.
            shape.fill(LinearGradient(colors: [.white.opacity(0.32), .clear, .black.opacity(0.22)],
                                      startPoint: .top, endPoint: .bottom))
            Image(systemName: tool.symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.2), radius: size * 0.03, y: size * 0.02)
            shape.strokeBorder(.white.opacity(0.18), lineWidth: max(0.5, size * 0.012))
        }
    }
}

/// An image from a file:// or https:// URL, with a placeholder while (or if) it doesn't load.
private struct RemoteImage<Placeholder: View>: View {
    let url: URL
    @ViewBuilder var placeholder: () -> Placeholder

    var body: some View {
        if url.isFileURL {
            if let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
            } else {
                placeholder()
            }
        } else {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().interpolation(.high).scaledToFill()
                } else {
                    placeholder()
                }
            }
        }
    }
}

// MARK: - Storefront pieces

private struct FeaturedBanner: View {
    let tool: StoreTool
    let store: ToolStore
    let open: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        HStack(spacing: 18) {
            ToolIcon(tool: tool, size: 84)
            VStack(alignment: .leading, spacing: 6) {
                Text("FEATURED")
                    .font(.system(size: 10, weight: .heavy))
                    .tracking(1)
                    .foregroundStyle(tool.tint)
                Text(tool.name)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                Text(tool.summary)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    StoreActionButton(tool: tool, store: store, large: true)
                    Button("Learn More", action: open)
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(
            ZStack {
                shape.fill(tool.tint.opacity(0.13))
                shape.fill(LinearGradient(colors: [tool.tint.opacity(0.22), .clear],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        )
        .overlay(shape.strokeBorder(tool.tint.opacity(0.3), lineWidth: 0.8))
        .contentShape(shape)
        .onTapGesture(perform: open)
    }
}

private struct StoreCard: View {
    let tool: StoreTool
    let store: ToolStore
    let open: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                ToolIcon(tool: tool, size: 50)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tool.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Text([tool.category, tool.developerName].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(tool.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
                Spacer(minLength: 4)
            }
            HStack {
                StoreStatusLine(tool: tool, store: store)
                Spacer(minLength: 6)
                StoreActionButton(tool: tool, store: store, large: false)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(shape.fill(Color.primary.opacity(hovering ? 0.065 : (scheme == .dark ? 0.045 : 0.035))))
        .overlay(shape.strokeBorder(hovering ? tool.tint.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 0.8))
        .contentShape(shape)
        .onTapGesture(perform: open)
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        .animation(PKMotion.hover, value: hovering)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Show details", open)
    }
}

/// Version, progress, error or "relaunch" under a card.
private struct StoreStatusLine: View {
    let tool: StoreTool
    let store: ToolStore

    var body: some View {
        if let phase = store.busy[tool.id] {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text(phase.label)
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
        } else if store.errors[tool.id] != nil {
            Label("Couldn't install", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5))
                .foregroundStyle(.orange)
        } else if store.pendingRelaunch.contains(tool.id) {
            Label("Relaunch to finish", systemImage: "arrow.clockwise")
                .font(.system(size: 10.5))
                .foregroundStyle(.blue)
        } else {
            Text(versionText)
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
        }
    }

    private var versionText: String {
        let status = store.status(of: tool)
        let mine = store.installed[tool.id]?.version
        switch status {
        case .updateAvailable: return "v\(mine ?? "?") → v\(tool.version)"
        case .installed: return "v\(mine ?? tool.version) · Installed"
        default:
            let size = tool.size > 0 ? " · " + ByteCountFormatter.string(fromByteCount: Int64(tool.size), countStyle: .file) : ""
            return "v\(tool.version)\(size)"
        }
    }
}

/// Install / Update / Open, depending on the tool's state.
private struct StoreActionButton: View {
    let tool: StoreTool
    let store: ToolStore
    let large: Bool

    var body: some View {
        let busy = store.busy[tool.id] != nil
        switch store.status(of: tool) {
        case .notInstalled:
            Button(busy ? "Installing…" : "Install") { Task { await store.install(tool) } }
                .buttonStyle(StorePillStyle(filled: true, tint: tool.tint, large: large))
                .disabled(busy)
        case .updateAvailable:
            Button(busy ? "Updating…" : "Update") { Task { await store.install(tool) } }
                .buttonStyle(StorePillStyle(filled: true, tint: tool.tint, large: large))
                .disabled(busy)
        case .installed:
            if let pane = store.settingsPane(for: tool.id) {
                Button("Open") { PocketknifeHost.openSettings(pane) }
                    .buttonStyle(StorePillStyle(filled: false, tint: tool.tint, large: large))
            } else {
                Label("Installed", systemImage: "checkmark")
                    .font(.system(size: large ? 12.5 : 11, weight: .semibold))
                    .foregroundStyle(tool.tint)
            }
        case .incompatible:
            Text("Needs newer Pocketknife")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
        case .included:
            Text("Included")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }
}

private struct RelaunchBanner: View {
    let store: ToolStore

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("Relaunch to finish")
                    .font(.system(size: 13, weight: .semibold))
                Text("The new version of \(names) takes over after Pocketknife restarts.")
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

    private var names: String {
        let names = store.pendingRelaunch.compactMap { store.installed[$0]?.listing.name }.sorted()
        return names.isEmpty ? "your tools" : ListFormatter.localizedString(byJoining: names)
    }
}

// MARK: - Detail page

private struct ToolDetailView: View {
    let tool: StoreTool
    let store: ToolStore
    let back: () -> Void
    private let permissions = Permissions.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Button(action: back) {
                Label("Tool Store", systemImage: "chevron.left")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(PKPressStyle())
            .foregroundStyle(Color.accentColor)
            .keyboardShortcut(.cancelAction)

            header

            if let error = store.errors[tool.id] {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.1)))
            }
            if store.pendingRelaunch.contains(tool.id) {
                RelaunchBanner(store: store)
            }

            factStrip

            if !tool.screenshotURLs.isEmpty {
                screenshots
            }

            section("About") {
                Text(tool.description ?? tool.summary)
                    .font(.system(size: 12.5))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let features = tool.features, !features.isEmpty {
                section("Features") {
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)],
                              alignment: .leading, spacing: 8) {
                        ForEach(features, id: \.self) { feature in
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(tool.tint)
                                Text(feature)
                                    .font(.system(size: 12))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }

            if let notes = tool.whatsNew, !notes.isEmpty {
                section("What's New") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Version \(tool.version)\(tool.released.map { " · \($0)" } ?? "")")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(notes)
                            .font(.system(size: 12.5))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            let added = store.contributions(for: tool.id)
            if !added.isEmpty {
                section("Adds to Pocketknife") {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(Array(added.enumerated()), id: \.offset) { _, line in
                            Label(line.text, systemImage: line.symbol)
                                .font(.system(size: 12))
                        }
                    }
                }
            }

            if !tool.permissionList.isEmpty {
                section("Permissions") {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(tool.permissionList) { permission in
                            permissionRow(permission)
                        }
                    }
                }
            }

            section("Information") {
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                    infoRow("Developer", tool.developerName)
                    infoRow("Version", tool.version)
                    if let mine = store.installed[tool.id] {
                        infoRow("Installed", "v\(mine.version), \(mine.installedAt.formatted(date: .abbreviated, time: .omitted))")
                    }
                    if tool.size > 0 {
                        infoRow("Size", ByteCountFormatter.string(fromByteCount: Int64(tool.size), countStyle: .file))
                    }
                    if let category = tool.category {
                        infoRow("Category", category)
                    }
                    infoRow("Compatibility", tool.isCompatible ? "Works with this version of Pocketknife" : "Needs a newer Pocketknife")
                }
                if let url = store.bundleURL(for: tool.id) {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        .buttonStyle(.link)
                        .font(.system(size: 11.5))
                        .padding(.top, 6)
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 20) {
            ToolIcon(tool: tool, size: 104)
            VStack(alignment: .leading, spacing: 5) {
                Text(tool.name)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text(tool.summary)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    StoreActionButton(tool: tool, store: store, large: true)
                    if let phase = store.busy[tool.id] {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.small)
                            Text(phase.label)
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    }
                    if store.installed[tool.id] != nil {
                        Button("Remove", role: .destructive) { confirmRemove() }
                            .buttonStyle(.link)
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                    }
                }
                .padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
    }

    /// Category · developer · version · size, as small labelled columns.
    private var factStrip: some View {
        HStack(spacing: 0) {
            fact(tool.category ?? "Tool", label: "Category", symbol: "square.grid.2x2")
            Divider().frame(height: 34)
            fact(tool.developerName, label: "Developer", symbol: "person.crop.circle")
            Divider().frame(height: 34)
            fact("v\(tool.version)", label: "Version", symbol: "number")
            Divider().frame(height: 34)
            fact(tool.permissionList.isEmpty ? "None" : "\(tool.permissionList.count)", label: "Permissions", symbol: "hand.raised")
        }
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private func fact(_ value: String, label: String, symbol: String) -> some View {
        VStack(spacing: 3) {
            Text(label.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var screenshots: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(tool.screenshotURLs, id: \.self) { url in
                    RemoteImage(url: url) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    }
                    .frame(width: 420, height: 262)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.8))
                }
            }
        }
    }

    private func permissionRow(_ permission: Permission) -> some View {
        let granted = permissions.status(permission) == .granted
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: permission.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(granted ? Color.green.gradient : Color.orange.gradient))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(permission.title)
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(granted ? "Granted" : "Asked when you first use it")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(granted ? .green : .secondary)
                }
                Text(permission.explanation)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12))
                .textSelection(.enabled)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 15, weight: .bold, design: .rounded))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

// MARK: - Styles

private struct StorePillStyle: ButtonStyle {
    var filled: Bool
    var tint: Color
    var large = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: large ? 13 : 11.5, weight: .semibold))
            .padding(.horizontal, large ? 18 : 12)
            .padding(.vertical, large ? 7 : 5)
            .foregroundStyle(filled ? Color.white : tint)
            .background(Capsule().fill(filled ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(tint.opacity(0.14))))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}
