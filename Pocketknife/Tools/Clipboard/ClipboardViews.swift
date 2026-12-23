import AppKit
import SwiftUI
import PocketknifeKit

/// The square on the left of a clipboard row: image thumbnail, file icon, or a coloured symbol.
struct ClipboardItemIcon: View {
    let item: ClipboardItem
    var size: CGFloat = 28

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        Group {
            if item.kind == .image, let image = ClipboardHistory.shared.thumbnail(for: item) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6))
            } else if item.kind == .files, let path = item.filePaths?.first {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                Image(systemName: item.symbol)
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(item.tint)
                    .frame(width: size, height: size)
                    .background(item.tint.opacity(0.16), in: shape)
            }
        }
        .accessibilityHidden(true)
    }
}

/// "[Safari icon] Safari · 5 min. ago"
struct ClipboardSourceLabel: View {
    let item: ClipboardItem

    var body: some View {
        HStack(spacing: 4) {
            if let icon = ClipboardAppInfo.icon(for: item.sourceBundleID) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 11, height: 11)
            }
            Text([item.sourceName, item.date.clipboardAge].compactMap { $0 }.joined(separator: " · "))
                .lineLimit(1)
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
    }
}

/// Small round icon button used for hover actions (pin, delete).
struct ClipboardIconButton: View {
    let symbol: String
    var color: Color = .secondary
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(hovering ? color : Color.secondary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.12 : 0.06)))
                .contentShape(Circle())
        }
        .buttonStyle(PKPressStyle())
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Keyboard hint chip, e.g. "⌘1".
struct ClipboardKeyChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .frame(minWidth: 20, minHeight: 15)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)))
    }
}

/// Behind-window blur for the floating history panel.
struct ClipboardVisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
