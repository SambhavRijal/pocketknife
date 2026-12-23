import AppKit
import SwiftUI
import PocketknifeKit

/// Drill-in body for Utilities ▸ Window Layout: a grid of clickable layout diagrams that
/// arrange the window of the app that was in front before the popover opened.
struct WindowLayoutPanel: View {
    private let manager = WindowLayoutManager.shared
    private let permissions = Permissions.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !permissions.isGranted(.accessibility) {
                WLAccessBanner { manager.requestAccess() }
            }

            WLTargetRow(app: manager.lastExternalApp)

            PKCard {
                ForEach(WindowLayout.Category.allCases) { category in
                    if category != WindowLayout.Category.allCases.first {
                        PKDivider()
                    }
                    PKCardSection(category.rawValue) {
                        WLLayoutGrid(category: category) { layout in
                            manager.applyFromPopover(layout)
                        }
                    }
                }
            }

            PKCard {
                PKCardSection {
                    Toggle(isOn: Binding(
                        get: { manager.edgeSnappingEnabled },
                        set: { manager.edgeSnappingEnabled = $0 }
                    )) {
                        HStack(spacing: 9) {
                            Image(systemName: "rectangle.and.hand.point.up.left.filled")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.green)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Snap to screen edges")
                                    .font(.system(size: 12))
                                Text("Drag a window to an edge or corner")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }
            }

            Text(manager.shortcutsEnabled
                 ? "Shortcuts use ⌃⌥ with arrows, U I J K, D F G and E T. Change them in Settings."
                 : "Keyboard shortcuts are off. Turn them on in Settings.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { permissions.refresh() }
    }
}

/// "Arranges Safari's front window" with the app's icon.
private struct WLTargetRow: View {
    let app: NSRunningApplication?

    var body: some View {
        HStack(spacing: 7) {
            if let app, let icon = app.icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: "macwindow")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
            }
            Group {
                if let name = app?.localizedName {
                    Text("Arranges the front window of ") + Text(name).fontWeight(.semibold)
                } else {
                    Text("Click a window in any app first.")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .padding(.horizontal, 2)
    }
}

/// Warning card with a button that opens the Accessibility prompt.
private struct WLAccessBanner: View {
    let grant: () -> Void

    var body: some View {
        PKCard {
            PKCardSection {
                HStack(spacing: 9) {
                    Image(systemName: "accessibility")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.orange)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Accessibility needed")
                            .font(.system(size: 12, weight: .semibold))
                        Text("To move other apps' windows")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    Button("Grant", action: grant)
                        .buttonStyle(ChipButtonStyle(isSelected: true))
                        .frame(width: 64)
                }
            }
        }
    }
}

/// One category's tiles; thirds get five columns so they share a single row.
private struct WLLayoutGrid: View {
    let category: WindowLayout.Category
    let action: (WindowLayout) -> Void

    var body: some View {
        let count = category == .thirds ? 5 : 4
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: count)
        LazyVGrid(columns: columns, spacing: 6) {
            ForEach(category.layouts) { layout in
                WLLayoutTile(layout: layout, color: category.color) {
                    action(layout)
                }
            }
        }
    }
}

/// A mini screen diagram, a short title and the shortcut, e.g. "Left / ⌃⌥←".
private struct WLLayoutTile: View {
    let layout: WindowLayout
    let color: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shortcut = layout.shortcutText
        Button(action: action) {
            VStack(spacing: 3) {
                WLLayoutDiagram(layout: layout, color: color)
                    .frame(height: 26)
                Text(layout.shortTitle)
                    .font(.system(size: 9.5, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(shortcut ?? "–")
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovering ? color.opacity(0.14) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(PKPressStyle())
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        .help(shortcut.map { "\(layout.title)  \($0)" } ?? layout.title)
        .accessibilityLabel(layout.title)
    }
}

/// A tiny screen with the target area filled in (or a symbol for moves like Restore).
struct WLLayoutDiagram: View {
    let layout: WindowLayout
    var color: Color = .accentColor

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let screen = RoundedRectangle(cornerRadius: 4, style: .continuous)
            ZStack(alignment: .topLeading) {
                screen.fill(Color.primary.opacity(0.07))
                screen.strokeBorder(Color.primary.opacity(0.22), lineWidth: 1)
                if let unit = layout.diagramRect {
                    let inset: CGFloat = 2.5
                    let width = size.width - 2 * inset
                    let height = size.height - 2 * inset
                    let rect = CGRect(
                        x: inset + unit.minX * width,
                        y: inset + unit.minY * height,
                        width: unit.width * width,
                        height: unit.height * height
                    ).insetBy(dx: 0.75, dy: 0.75)
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(color.gradient)
                        .frame(width: max(rect.width, 1), height: max(rect.height, 1))
                        .offset(x: rect.minX, y: rect.minY)
                } else {
                    Image(systemName: layout.symbol)
                        .font(.system(size: min(size.height * 0.5, 12), weight: .semibold))
                        .foregroundStyle(color)
                        .frame(width: size.width, height: size.height)
                }
            }
        }
        .aspectRatio(16.0 / 10.0, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
