import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

/// The Utilities tab: a list of rows, each opening its utility's panel with a back button.
struct UtilitiesView: View {
    @AppStorage("menu.openUtility") private var openRaw = ""
    @Environment(\.colorScheme) private var scheme

    private let registry = ModuleRegistry.shared

    private var open: UtilityItem? { openRaw.isEmpty ? nil : registry.utility(id: openRaw) }

    var body: some View {
        if let open {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(PKMotion.shift) { openRaw = "" }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24)
                            .panelCard(cornerRadius: 7)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PKPressStyle())
                    .foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .help("Back to Utilities")

                    Label {
                        Text(open.title)
                    } icon: {
                        Image(systemName: open.symbol).foregroundStyle(open.color)
                    }
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                }
                open.panel()
            }
            .transition(PKMotion.pageTransition)
        } else {
            PKCard {
                VStack(spacing: 0) {
                    ForEach(Array(registry.utilities.enumerated()), id: \.element) { index, item in
                        if index > 0 { PKDivider() }
                        UtilityRow(item: item) {
                            withAnimation(PKMotion.shift) { openRaw = item.id }
                        }
                    }
                }
            }
            .transition(PKMotion.pageTransition)

            Button {
                MenuBarPopover.dismiss()
                SettingsWindowController.shared.show(pane: .store)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "bag.fill")
                        .foregroundStyle(.blue)
                    Text("Get more tools")
                    Spacer()
                    if ToolStore.shared.updateCount > 0 {
                        Text("\(ToolStore.shared.updateCount) update\(ToolStore.shared.updateCount == 1 ? "" : "s")")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.orange))
                    }
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .panelCard(cornerRadius: 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(PKPressStyle())
        }
    }
}

private struct UtilityRow: View {
    let item: UtilityItem
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: item.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(item.color)
                    .frame(width: 26, height: 26)
                    .background(item.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.system(size: 12.5, weight: .medium))
                    Text(item.subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if let name = item.shortcut, let shortcut = KeyboardShortcuts.getShortcut(for: KeyboardShortcuts.Name(name)) {
                    Text(shortcut.description)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(hovering ? 0.06 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(PKPressStyle())
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
    }
}
