import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

// MARK: - Tile

/// A favourite as a coloured circle + title, like the popover's ToolTile.
struct QuickPanelTile: View {
    let item: QuickPanelItem
    var number: Int?
    var isHighlighted = false

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(isHighlighted ? AnyShapeStyle(item.color.gradient) : AnyShapeStyle(item.color.opacity(0.16)))
                Image(systemName: item.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isHighlighted ? Color.white : item.color)
            }
            .frame(width: 36, height: 36)
            .shadow(color: isHighlighted ? item.color.opacity(0.45) : .clear, radius: 5, y: 1)

            Text(item.title)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
                .frame(height: 26, alignment: .top)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 9)
        .padding(.bottom, 4)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isHighlighted ? item.color.opacity(0.14) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isHighlighted ? item.color.opacity(0.55) : Color.primary.opacity(0.06), lineWidth: 1)
        )
        .overlay(alignment: .topLeading) {
            if let number, number <= 9 {
                Text("\(number)")
                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(7)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Floating HUD

/// What the floating Quick Panel shows.
struct QuickPanelHUD: View {
    private let quickPanel = QuickPanel.shared
    private static let tileWidth: CGFloat = 72
    @State private var appeared = false

    var body: some View {
        let items = quickPanel.presentedItems

        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Quick Panel")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text("1–9 · ↩︎ run · esc")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 2)

            // Plain rows rather than a lazy grid, so the hosting view's fitting size is exact.
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(stride(from: 0, to: items.count, by: QuickPanel.columns)), id: \.self) { start in
                    HStack(spacing: 6) {
                        ForEach(start..<min(start + QuickPanel.columns, items.count), id: \.self) { index in
                            tile(items[index], index: index)
                        }
                    }
                }
            }
        }
        .padding(12)
        .pkSurface(cornerRadius: 18, floating: true)
        .padding(14) // room for the shadow
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .scaleEffect(appeared || PKMotion.reduceMotion ? 1 : 0.92)
        .fixedSize()
        .animation(PKMotion.hover, value: quickPanel.highlightedIndex)
        .onAppear { withAnimation(PKMotion.open) { appeared = true } }
        .onChange(of: quickPanel.isOpen) { _, isOpen in
            if !isOpen { withAnimation(PKMotion.close) { appeared = false } }
        }
    }

    private func tile(_ item: QuickPanelItem, index: Int) -> some View {
        QuickPanelTile(item: item, number: index + 1, isHighlighted: quickPanel.highlightedIndex == index)
            .frame(width: Self.tileWidth)
            .onHover { inside in
                if inside { quickPanel.highlightedIndex = index }
            }
            .onTapGesture { quickPanel.run(at: index) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.title)
            .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Popover body

/// Drill-in body for Quick Panel in the popover's Utilities tab: the favourites grid
/// (click to run), "Edit favourites…" and the shortcut hint.
struct QuickPanelPanel: View {
    private let quickPanel = QuickPanel.shared
    @State private var hoveredID: String?

    var body: some View {
        let items = quickPanel.favoriteItems
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: QuickPanel.columns)

        VStack(alignment: .leading, spacing: 8) {
            if items.isEmpty {
                Text("No favourites yet. Add some to see them here and in the floating panel.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .panelCard()
            } else {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        Button {
                            PocketknifeHost.dismissPopover()
                            quickPanel.run(item)
                        } label: {
                            QuickPanelTile(item: item, number: index + 1, isHighlighted: hoveredID == item.id)
                        }
                        .buttonStyle(PKPressStyle())
                        .onHover { inside in
                            if inside {
                                hoveredID = item.id
                            } else if hoveredID == item.id {
                                hoveredID = nil
                            }
                        }
                        .help(item.title)
                    }
                }
            }

            HStack(spacing: 6) {
                Button {
                    PocketknifeHost.dismissPopover()
                    QuickPanel.openSettings()
                } label: {
                    Label("Edit favourites…", systemImage: "star")
                }
                .buttonStyle(ChipButtonStyle(isSelected: false))

                Button {
                    PocketknifeHost.dismissPopover()
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        quickPanel.show()
                    }
                } label: {
                    Label("Open panel", systemImage: "square.grid.2x2")
                }
                .buttonStyle(ChipButtonStyle(isSelected: false))
            }

            HStack(spacing: 4) {
                Image(systemName: "keyboard")
                if let shortcut = KeyboardShortcuts.getShortcut(for: .quickPanel) {
                    Text("Press \(shortcut.description) anywhere to open it near the pointer.")
                } else {
                    Text("Set a shortcut in Settings to open it near the pointer.")
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 4)
        }
    }
}

// MARK: - Settings

/// A Form pane for Settings: the Quick Panel shortcut and its favourites.
struct QuickPanelSettingsView: View {
    private let quickPanel = QuickPanel.shared

    var body: some View {
        let favorites = quickPanel.favoriteItems
        let others = QuickPanelRegistry.allItems.filter { !quickPanel.isFavorite($0.id) }
        let isFull = quickPanel.favoriteIDs.count >= QuickPanel.maxFavorites

        Form {
            Section {
                LabeledContent("Open Quick Panel") {
                    KeyboardShortcuts.Recorder(for: .quickPanel)
                }
            } footer: {
                Text("Opens a palette of your favourite tools next to the pointer. Use the arrow keys and Return, or press 1–9.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                if favorites.isEmpty {
                    Text("No favourites. Add some below.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(favorites.enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 10) {
                        Text("\(index + 1)")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .frame(width: 16)
                        QuickPanelSettingsIcon(item: item)
                        Text(item.title)
                        Spacer(minLength: 8)
                        Button {
                            withAnimation(PKMotion.shift) { quickPanel.moveFavorite(item.id, by: -1) }
                        } label: {
                            Image(systemName: "chevron.up")
                        }
                        .buttonStyle(.borderless)
                        .disabled(index == 0)
                        .help("Move up")
                        Button {
                            withAnimation(PKMotion.shift) { quickPanel.moveFavorite(item.id, by: 1) }
                        } label: {
                            Image(systemName: "chevron.down")
                        }
                        .buttonStyle(.borderless)
                        .disabled(index == favorites.count - 1)
                        .help("Move down")
                        Button {
                            withAnimation(PKMotion.shift) { quickPanel.removeFavorite(item.id) }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.borderless)
                        .help("Remove from favourites")
                    }
                }
            } header: {
                Text("Favourites (\(favorites.count) of \(QuickPanel.maxFavorites))")
            } footer: {
                HStack {
                    Spacer()
                    Button("Restore Defaults") { quickPanel.restoreDefaultFavorites() }
                }
            }

            if !others.isEmpty {
                Section("Add") {
                    ForEach(others) { item in
                        HStack(spacing: 10) {
                            QuickPanelSettingsIcon(item: item)
                            Text(item.title)
                            Spacer(minLength: 8)
                            Button {
                                withAnimation(PKMotion.shift) { quickPanel.addFavorite(item.id) }
                            } label: {
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(isFull ? Color.secondary : Color.green)
                            }
                            .buttonStyle(.borderless)
                            .disabled(isFull)
                            .help(isFull ? "Favourites are full (\(QuickPanel.maxFavorites))" : "Add to favourites")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct QuickPanelSettingsIcon: View {
    let item: QuickPanelItem

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(item.color.gradient)
            Image(systemName: item.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
    }
}
