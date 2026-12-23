import AppKit
import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

/// Body of the Screen Recording utility (the lead draws the back button and title).
struct ScreenRecordingPanel: View {
    private let recorder = ScreenRecorder.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if recorder.isBusy {
                RecordingStatusCard()
            }

            SourceCard()
            OptionsCard()
            QualityCard()

            Button {
                recorder.toggle()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: recorder.isRecording ? "stop.fill" : "record.circle.fill")
                        .font(.system(size: 14, weight: .bold))
                    Text(recordTitle)
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(Color.red.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(PKPressStyle())
            .disabled(recorder.phase == .saving)
            .help(recorder.isRecording ? "Stop and save the recording" : "Start recording")

            HStack {
                Text("Start / stop shortcut")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                KeyboardShortcuts.Recorder(for: .screenRecording)
                    .controlSize(.small)
            }

            RecentRecordingsCard()
        }
        .pkAccent()
        .onAppear { recorder.refreshRecents() }
    }

    private var recordTitle: String {
        switch recorder.phase {
        case .idle: return "Record \(recorder.source.title)"
        case .preparing: return "Cancel"
        case .countdown(let number): return "Starting in \(number)… (Cancel)"
        case .recording: return "Stop · \(recorder.elapsedText)"
        case .saving: return "Saving…"
        }
    }
}

// MARK: - Status

private struct RecordingStatusCard: View {
    private let recorder = ScreenRecorder.shared

    var body: some View {
        PKCard {
            PKCardSection {
                HStack(spacing: 9) {
                    Circle().fill(Color.red).frame(width: 9, height: 9)
                    Text(statusText)
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text(recorder.elapsedText)
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private var statusText: String {
        switch recorder.phase {
        case .preparing: "Getting ready…"
        case .countdown(let number): "Starting in \(number)…"
        case .recording: "Recording"
        case .saving: "Saving…"
        case .idle: ""
        }
    }
}

// MARK: - Source

private struct SourceCard: View {
    @Bindable private var recorder = ScreenRecorder.shared

    var body: some View {
        PKCard {
            PKCardSection("Record") {
                HStack(spacing: 6) {
                    ForEach(RecordingSource.allCases) { source in
                        SourceTile(source: source, isSelected: recorder.source == source) {
                            recorder.source = source
                        }
                    }
                }
                .disabled(recorder.isBusy)

                if recorder.source == .window {
                    WindowPicker()
                } else {
                    Text(recorder.source == .display
                         ? "Records the display your pointer is on."
                         : "Drag to select an area after you press Record.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct SourceTile: View {
    let source: RecordingSource
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: source.symbol)
                    .font(.system(size: 15, weight: .semibold))
                Text(source.title)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? Color.red.opacity(0.85) : Color.primary.opacity(0.07))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(PKPressStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct WindowPicker: View {
    @Bindable private var recorder = ScreenRecorder.shared

    var body: some View {
        HStack(spacing: 6) {
            Menu {
                Button("Frontmost window") { recorder.selectedWindowID = nil }
                if !recorder.windows.isEmpty { Divider() }
                ForEach(recorder.windows) { window in
                    Button(label(for: window)) { recorder.selectedWindowID = window.id }
                }
            } label: {
                Text(selectedTitle)
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .menuStyle(.borderlessButton)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            Button {
                Task { await recorder.refreshWindows() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .help("Refresh the window list")
        }
        .task { await recorder.refreshWindows() }
    }

    private var selectedTitle: String {
        guard let id = recorder.selectedWindowID,
              let window = recorder.windows.first(where: { $0.id == id }) else {
            return "Frontmost window"
        }
        return label(for: window)
    }

    private func label(for window: ScreenRecorder.WindowChoice) -> String {
        window.appName.isEmpty || window.appName == window.title
            ? window.title
            : "\(window.appName) — \(window.title)"
    }
}

// MARK: - Options

private struct OptionsCard: View {
    @Bindable private var recorder = ScreenRecorder.shared

    var body: some View {
        PKCard {
            PKCardSection("Options") {
                OptionToggle(symbol: "speaker.wave.2.fill", color: .blue, title: "System audio", isOn: $recorder.capturesSystemAudio)
                OptionToggle(symbol: "mic.fill", color: .orange, title: "Microphone", isOn: $recorder.capturesMicrophone)
                OptionToggle(symbol: "cursorarrow", color: .purple, title: "Show pointer", isOn: $recorder.showsCursor)
                if ScreenRecorder.supportsClickHighlights {
                    OptionToggle(symbol: "cursorarrow.click.2", color: .pink, title: "Highlight clicks", isOn: $recorder.showsClicks)
                        .disabled(!recorder.showsCursor)
                }
                OptionToggle(symbol: "timer", color: .teal, title: "3-second countdown", isOn: $recorder.usesCountdown)
            }
        }
        .disabled(recorder.isBusy)
    }
}

private struct OptionToggle: View {
    let symbol: String
    let color: Color
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(title)
                .font(.system(size: 12))
            Spacer(minLength: 6)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }
}

// MARK: - Quality

private struct QualityCard: View {
    @Bindable private var recorder = ScreenRecorder.shared

    var body: some View {
        PKCard {
            PKCardSection("Quality") {
                HStack(spacing: 8) {
                    Text("Frame rate")
                        .font(.system(size: 11.5))
                        .frame(width: 70, alignment: .leading)
                    Picker("Frame rate", selection: $recorder.frameRate) {
                        Text("30 fps").tag(30)
                        Text("60 fps").tag(60)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                HStack(spacing: 8) {
                    Text("Format")
                        .font(.system(size: 11.5))
                        .frame(width: 70, alignment: .leading)
                    Picker("Format", selection: $recorder.codec) {
                        ForEach(RecordingCodec.allCases) { codec in
                            Text(codec.title).tag(codec)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .help(recorder.codec.help)
            }
        }
        .disabled(recorder.isBusy)
    }
}

// MARK: - Recents

private struct RecentRecordingsCard: View {
    private let recorder = ScreenRecorder.shared

    var body: some View {
        if !recorder.recentRecordings.isEmpty {
            PKCard {
                PKCardSection("Recent") {
                    ForEach(recorder.recentRecordings, id: \.self) { url in
                        RecentRow(url: url)
                    }
                }
            }
        }
    }
}

private struct RecentRow: View {
    let url: URL
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "film.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.red)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.deletingPathExtension().lastPathComponent)
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let size = ScreenRecorder.fileSize(url) {
                    Text(size)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Button {
                FileResultToast.copy([url])
                Toast.shared.show("Copied", message: url.lastPathComponent, symbol: "doc.on.doc.fill")
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy file")
            Button {
                FileResultToast.reveal([url])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
        }
        .font(.system(size: 11))
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .help("Double-click to open")
    }
}
