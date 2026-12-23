import SwiftUI
import PocketknifeKit

/// Last picked colors, shown under the Capture grid once something has been picked.
struct RecentColorsView: View {
    private let tool = ColorPickerTool.shared
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 2)

    var body: some View {
        let current = tool.selected ?? tool.history.first

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("RECENT COLORS")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { tool.clearHistory() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 10))
            }

            HStack(spacing: 6) {
                ForEach(tool.history) { color in
                    let isCurrent = color == current
                    Button {
                        tool.selected = color
                    } label: {
                        Circle()
                            .fill(color.color)
                            .frame(width: 22, height: 22)
                            .overlay(
                                Circle().strokeBorder(isCurrent ? Appearance.shared.accentColor : Color.primary.opacity(0.2), lineWidth: isCurrent ? 2 : 1)
                            )
                    }
                    .buttonStyle(PKPressStyle())
                    .help(color.hex)
                    .accessibilityLabel("Color \(color.hex)")
                }
            }

            if let current {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(PickedColor.Format.allCases) { format in
                        Button {
                            tool.copy(current, as: format)
                        } label: {
                            HStack(spacing: 4) {
                                Text(format.rawValue)
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text(format.string(for: current))
                                    .font(.system(size: 10, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 0)
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PKPressStyle())
                        .help("Copy \(format.string(for: current))")
                    }
                }
            }
        }
        .padding(10)
        .pkSurface(panel: true)
    }
}
