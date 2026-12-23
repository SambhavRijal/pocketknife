import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PocketknifeKit

/// Body of the Media Tools utility (the lead draws the back button and title).
struct MediaToolsPanel: View {
    @Bindable private var media = MediaTools.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ToolPicker()
            DropZone()
            OptionsSection()
            RunSection()
        }
        .pkAccent()
    }
}

// MARK: - Tool picker

private struct ToolPicker: View {
    @Bindable private var media = MediaTools.shared

    var body: some View {
        HStack(spacing: 5) {
            ForEach(MediaTool.allCases) { tool in
                let isSelected = media.tool == tool
                let color = Color(nsColor: tool.color)
                Button {
                    media.tool = tool
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tool.symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.white : color)
                            .frame(width: 28, height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isSelected ? AnyShapeStyle(color.gradient) : AnyShapeStyle(color.opacity(0.14)))
                            )
                        Text(tool.title)
                            .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PKPressStyle())
                .help(tool.longTitle)
                .accessibilityLabel(tool.longTitle)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .panelCard(cornerRadius: 12)
        .disabled(media.isWorking)
    }
}

// MARK: - Files

private struct DropZone: View {
    private let media = MediaTools.shared
    @State private var targeted = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let color = Color(nsColor: media.tool.color)
        VStack(spacing: 8) {
            if media.files.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: media.tool.acceptsVideo ? "film.stack" : "photo.on.rectangle.angled")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(color)
                    Text(media.tool.acceptsVideo
                         ? (media.tool.allowsMultiple ? "Drop videos here" : "Drop a video here")
                         : "Drop images here")
                        .font(.system(size: 12, weight: .medium))
                    Button("Choose Files…") { media.chooseFiles() }
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(media.files.prefix(5), id: \.self) { url in
                        FileRow(url: url)
                    }
                    if media.files.count > 5 {
                        Text("+ \(media.files.count - 5) more")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Button(media.tool.allowsMultiple ? "Add…" : "Replace…") { media.chooseFiles() }
                        Spacer()
                        Button("Clear") { media.clear() }
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                    .padding(.top, 2)
                    .disabled(media.isWorking)
                }
                .padding(10)
            }
        }
        .frame(maxWidth: .infinity)
        .background(shape.fill(targeted ? color.opacity(0.12) : PanelChrome.cardFill(scheme)))
        .overlay(
            shape.strokeBorder(targeted ? color : PanelChrome.border(scheme),
                               style: StrokeStyle(lineWidth: targeted ? 1.5 : 0.7, dash: media.files.isEmpty ? [5, 3] : []))
        )
        .dropDestination(for: URL.self) { urls, _ in
            guard !media.isWorking else { return false }
            media.add(urls)
            return true
        } isTargeted: { targeted = $0 }
    }
}

private struct FileRow: View {
    let url: URL
    private let media = MediaTools.shared

    var body: some View {
        HStack(spacing: 7) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 16, height: 16)
            Text(url.lastPathComponent)
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Text(MediaTools.size(MediaProcessors.fileSize(url)))
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button {
                media.remove(url)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(PKPressStyle())
            .disabled(media.isWorking)
            .help("Remove")
        }
    }
}

// MARK: - Options

private struct OptionsSection: View {
    @Bindable private var media = MediaTools.shared

    var body: some View {
        PKCard {
            PKCardSection("Options") {
                switch media.tool {
                case .compress: compressOptions
                case .gif: gifOptions
                case .convert: convertOptions
                case .watermark: watermarkOptions
                case .text: textOptions
                }
            }
        }
        .disabled(media.isWorking)
    }

    private var compressOptions: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(MediaProcessors.CompressionLevel.allCases) { level in
                    Button(level.title) { media.compressionLevel = level }
                        .buttonStyle(ChipButtonStyle(isSelected: media.compressionLevel == level))
                }
            }
            Text("\(media.compressionLevel.detail). Saved as “-compressed.mp4” next to the original. Smaller videos are never upscaled.")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var gifOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            labeledRow("Frame rate") {
                Picker("Frame rate", selection: $media.gifFPS) {
                    Text("10 fps").tag(10)
                    Text("15 fps").tag(15)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            labeledRow("Width") {
                Picker("Width", selection: $media.gifWidth) {
                    Text("480 px").tag(480)
                    Text("720 px").tag(720)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            labeledRow("Trim (s)") {
                HStack(spacing: 4) {
                    TextField("Start", value: $media.gifStart, format: .number.precision(.fractionLength(0...1)))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .multilineTextAlignment(.trailing)
                    Text("to").font(.system(size: 11)).foregroundStyle(.secondary)
                    TextField("End", value: $media.gifEnd, format: .number.precision(.fractionLength(0...1)))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .multilineTextAlignment(.trailing)
                }
            }
            Text(gifNote)
                .font(.system(size: 10.5))
                .foregroundStyle(gifTooLong ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var gifTooLong: Bool {
        media.gifEnd - media.gifStart > MediaProcessors.maxGIFDuration
    }

    private var gifNote: String {
        var note = "Up to \(Int(MediaProcessors.maxGIFDuration)) seconds; loops forever."
        if let duration = media.videoDuration {
            note = "Video is \(String(format: "%.1f", duration)) s. " + note
        }
        if gifTooLong {
            note += " Only the first \(Int(MediaProcessors.maxGIFDuration)) s will be used."
        }
        return note
    }

    private var convertOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(MediaProcessors.ImageFormat.allCases) { format in
                    Button(format.title) { media.imageFormat = format }
                        .buttonStyle(ChipButtonStyle(isSelected: media.imageFormat == format))
                        .disabled(!format.isWritable)
                }
            }
            if media.imageFormat.isLossy {
                labeledRow("Quality") {
                    HStack(spacing: 6) {
                        Slider(value: $media.jpegQuality, in: 0.4...1)
                            .controlSize(.small)
                        Text("\(Int((media.jpegQuality * 100).rounded()))%")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            }
            HStack(spacing: 6) {
                Toggle("Limit size to", isOn: $media.resizes)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))
                Picker("Max size", selection: $media.maxDimension) {
                    ForEach([640, 1024, 1600, 2048, 3000, 4096], id: \.self) { size in
                        Text("\(size) px").tag(size)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .disabled(!media.resizes)
            }
            Text("Reads anything macOS can open, including WebP. WebP can't be written: macOS has no WebP encoder.")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var watermarkOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Watermark text", text: $media.watermarkText)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
            labeledRow("Position") {
                HStack(spacing: 4) {
                    ForEach(MediaProcessors.WatermarkPosition.allCases) { position in
                        Button {
                            media.watermarkPosition = position
                        } label: {
                            Image(systemName: position.symbol)
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(ChipButtonStyle(isSelected: media.watermarkPosition == position))
                        .help(position.title)
                    }
                }
            }
            labeledRow("Opacity") {
                HStack(spacing: 6) {
                    Slider(value: $media.watermarkOpacity, in: 0.15...1)
                        .controlSize(.small)
                    Text("\(Int((media.watermarkOpacity * 100).rounded()))%")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .frame(width: 34, alignment: .trailing)
                }
            }
            labeledRow("Size") {
                Picker("Size", selection: $media.watermarkSize) {
                    Text("S").tag(0.03)
                    Text("M").tag(0.05)
                    Text("L").tag(0.08)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
    }

    private var textOptions: some View {
        Text("Reads text in any language macOS supports (Live Text, then Vision) and copies it to the clipboard.")
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func labeledRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11.5))
                .frame(width: 62, alignment: .leading)
            content()
        }
    }
}

// MARK: - Run & results

private struct RunSection: View {
    private let media = MediaTools.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if media.isWorking {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(media.status ?? "Working…")
                            .font(.system(size: 11))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text("\(Int((media.progress * 100).rounded()))%")
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                    }
                    PKMeter(fraction: media.progress, color: Color(nsColor: media.tool.color))
                    Button("Cancel") { media.cancel() }
                        .buttonStyle(ChipButtonStyle(isSelected: false, isDestructive: true))
                }
            } else {
                Button {
                    media.run()
                } label: {
                    Label(runTitle, systemImage: media.tool.symbol)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(media.canRun ? Color.white : .secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(Color(nsColor: media.tool.color).gradient.opacity(media.canRun ? 1 : 0.4),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(PKPressStyle())
                .disabled(!media.canRun)
            }

            if let summary = media.resultSummary {
                PKCard {
                    PKCardSection {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text(summary)
                                .font(.system(size: 11.5))
                                .lineLimit(2)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            if !media.outputs.isEmpty {
                                Button {
                                    FileResultToast.reveal(media.outputs)
                                } label: {
                                    Image(systemName: "folder")
                                }
                                .buttonStyle(.borderless)
                                .help("Show in Finder")
                            }
                        }
                        if let text = media.extractedText, media.tool == .text {
                            ScrollView {
                                Text(text)
                                    .font(.system(size: 11))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 120)
                        }
                    }
                }
            }

            if let error = media.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var runTitle: String {
        let count = media.files.count
        switch media.tool {
        case .compress: return count > 1 ? "Compress \(count) Videos" : "Compress"
        case .gif: return "Make GIF"
        case .convert: return count > 1 ? "Convert \(count) Images" : "Convert"
        case .watermark: return count > 1 ? "Watermark \(count) Images" : "Add Watermark"
        case .text: return "Extract & Copy Text"
        }
    }
}
