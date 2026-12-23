import AppKit
import CoreAudio
import SwiftUI
import PocketknifeKit

// The Audio tab: the default output and input (device, volume, mute, switch device) and a
// per-app volume mixer. Everything updates live from Core Audio.

/// Full content of the Audio tab.
struct AudioPanel: View {
    var body: some View {
        VStack(spacing: 10) {
            AudioDeviceCard(scope: .output)
            AudioDeviceCard(scope: .input)
            AppMixerCard()
        }
        .onAppear {
            AudioDeviceManager.shared.start()
            AppVolumeMixer.shared.start()
        }
    }
}

// MARK: - Devices

/// "Output" / "Input" card: current device (click to pick another) and its volume.
private struct AudioDeviceCard: View {
    let scope: AudioScope
    private let manager = AudioDeviceManager.shared
    @State private var showsDevices = false
    @State private var hovering = false

    var body: some View {
        let current = manager.defaultDevice(for: scope)
        let devices = manager.devices(for: scope)
        PKCard {
            PKCardSection(scope == .output ? "Output" : "Input") {
                Button {
                    withAnimation(PKMotion.shift) { showsDevices.toggle() }
                } label: {
                    HStack(spacing: 9) {
                        AudioDeviceIcon(device: current, scope: scope)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(current?.name ?? (scope == .output ? "No output" : "No input"))
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                            Text(current.map { $0.subtitle(for: scope) } ?? "Not connected")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        if devices.count > 1 {
                            Text("\(devices.count)")
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(showsDevices ? 180 : 0))
                    }
                    .padding(4)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(hovering ? 0.06 : 0))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(PKPressStyle())
                .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
                .help(scope == .output ? "Choose output device" : "Choose input device")

                DeviceVolumeRow(scope: scope, state: manager.volume(for: scope), device: current)
            }

            if showsDevices {
                PKDivider()
                PKCardSection(scope == .output ? "Play sound through" : "Record sound from") {
                    VStack(spacing: 2) {
                        if devices.isEmpty {
                            Text("No devices found")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(devices) { device in
                            AudioDeviceRow(device: device, scope: scope, isSelected: device.id == current?.id) {
                                manager.setDefault(device, scope: scope)
                            }
                        }
                    }
                }
                .transition(PKMotion.unfoldTransition)
            }
        }
    }
}

/// Mute button, volume slider and percentage for the default device.
private struct DeviceVolumeRow: View {
    let scope: AudioScope
    let state: AudioDeviceManager.VolumeState?
    let device: AudioDevice?
    private let manager = AudioDeviceManager.shared

    var body: some View {
        if let state, state.canSetVolume || state.canMute {
            let tint = device?.tint ?? .accentColor
            HStack(spacing: 8) {
                Button {
                    manager.toggleMute(scope: scope)
                } label: {
                    Image(systemName: symbol(state))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(state.isMuted ? Color.red : tint)
                        .frame(width: 24, height: 24)
                        .background((state.isMuted ? Color.red : tint).opacity(0.15), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(PKPressStyle())
                .disabled(!state.canMute)
                .help(state.isMuted ? "Unmute" : "Mute")

                Slider(value: Binding(
                    get: { Double(state.level) },
                    set: { manager.setVolume(Float($0), scope: scope) }
                ), in: 0...1)
                .controlSize(.small)
                .tint(tint)
                .disabled(!state.canSetVolume)
                .opacity(state.isMuted ? 0.55 : 1)

                Text(state.isMuted ? "Muted" : "\(Int((state.level * 100).rounded()))%")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(state.isMuted ? Color.red : Color.primary)
                    .lineLimit(1)
                    .frame(width: 46, alignment: .trailing)
            }
        } else if device != nil {
            Label(scope == .output ? "Volume is set on the device itself" : "This input has no adjustable level",
                  systemImage: "info.circle")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
    }

    private func symbol(_ state: AudioDeviceManager.VolumeState) -> String {
        if scope == .input { return state.isMuted ? "mic.slash.fill" : "mic.fill" }
        if state.isMuted { return "speaker.slash.fill" }
        switch state.level {
        case ..<0.01: return "speaker.fill"
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
}

/// One device in the picker list.
private struct AudioDeviceRow: View {
    let device: AudioDevice
    let scope: AudioScope
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                AudioDeviceIcon(device: device, scope: scope, size: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text(device.name)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .lineLimit(1)
                    Text(device.subtitle(for: scope))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? PanelChrome.activeFill(scheme) : (hovering ? Color.primary.opacity(0.06) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PKPressStyle())
        .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Coloured transport icon in a rounded tile: speaker, headphones, AirPods, display, USB…
private struct AudioDeviceIcon: View {
    let device: AudioDevice?
    let scope: AudioScope
    var size: CGFloat = 28

    var body: some View {
        let tint = device?.tint ?? .gray
        Image(systemName: device?.symbol(for: scope) ?? (scope == .output ? "speaker.slash" : "mic.slash"))
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
    }
}

extension AudioDevice {
    func symbol(for scope: AudioScope) -> String {
        let lowered = name.lowercased()
        if lowered.contains("airpods max") { return "airpodsmax" }
        if lowered.contains("airpods pro") { return "airpodspro" }
        if lowered.contains("airpods") { return "airpods" }
        if lowered.contains("iphone") { return "iphone" }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            if scope == .input { return "mic.fill" }
            return headphonesPlugged ? "headphones" : "speaker.wave.2.fill"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return lowered.contains("speaker") ? "hifispeaker.fill" : "headphones"
        case kAudioDeviceTransportTypeHDMI:
            return "tv"
        case kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeThunderbolt:
            return "display"
        case kAudioDeviceTransportTypeUSB:
            return scope == .input ? "mic.fill" : "cable.connector"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        case kAudioDeviceTransportTypeVirtual:
            return "waveform"
        case kAudioDeviceTransportTypeAggregate:
            return "square.stack.3d.up.fill"
        default:
            return scope == .output ? "hifispeaker.fill" : "mic.fill"
        }
    }

    var tint: Color {
        if name.lowercased().contains("iphone") { return .green }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return .blue
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .indigo
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeThunderbolt: return .purple
        case kAudioDeviceTransportTypeUSB: return .orange
        case kAudioDeviceTransportTypeAirPlay: return .teal
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return .gray
        default: return .pink
        }
    }

    /// "Built-in · Headphones", "Bluetooth", "USB"…
    func subtitle(for scope: AudioScope) -> String {
        if transport == kAudioDeviceTransportTypeBuiltIn, scope == .output, headphonesPlugged {
            return "Built-in · Headphones"
        }
        return transportName
    }
}

// MARK: - Apps

/// Per-app volume: one slider (0–150 %) and mute button per app playing sound.
struct AppMixerCard: View {
    private let mixer = AppVolumeMixer.shared

    var body: some View {
        PKCard {
            PKCardSection("Apps", accessory: {
                HStack(spacing: 6) {
                    if mixer.hasAdjustments {
                        Button("Reset All") { mixer.resetAll() }
                            .buttonStyle(PKPressStyle())
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .help("Put every app back to 100 %")
                    }
                    PinToMenuBarButton(pin: .mixer)
                }
            }, content: {
                if !AppVolumeMixer.isPerAppVolumeSupported {
                    AudioNote(symbol: "info.circle.fill", color: .orange,
                              text: "Per-app volume needs macOS 14.2 or later. Apps playing sound are listed below.")
                }

                if mixer.apps.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "speaker.zzz.fill")
                        Text("No apps are playing sound")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                } else {
                    VStack(spacing: 10) {
                        ForEach(mixer.apps) { app in
                            AppVolumeRow(app: app)
                        }
                    }
                }

                if !mixer.silentApps.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        AudioNote(symbol: "exclamationmark.triangle.fill", color: .orange,
                                  text: "No sound is reaching Pocketknife. Allow it under Privacy & Security ▸ Screen & System Audio Recording, or reset the app to 100 %.")
                        Button("Open Privacy Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(ChipButtonStyle(isSelected: false))
                    }
                }

                if let error = mixer.lastError {
                    AudioNote(symbol: "exclamationmark.triangle.fill", color: .red, text: error)
                }

                if AppVolumeMixer.isPerAppVolumeSupported && !mixer.apps.isEmpty {
                    Text("Apps at 100 % play untouched; others are routed through Pocketknife.")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                }
            })
        }
    }
}

/// Icon, name, level and mute for one app, with its slider underneath.
private struct AppVolumeRow: View {
    let app: AudioApp
    private let mixer = AppVolumeMixer.shared

    var body: some View {
        let setting = mixer.volumeSetting(for: app.id)
        let supported = AppVolumeMixer.isPerAppVolumeSupported
        let tint = levelColor(setting)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Group {
                    if let icon = app.icon {
                        Image(nsImage: icon).resizable().interpolation(.high)
                    } else {
                        Image(systemName: "app.dashed")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 20, height: 20)

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        Text(app.name)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        if app.isPlaying {
                            Image(systemName: "waveform")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.green)
                                .help("Playing")
                        }
                    }
                    if app.isBrowser {
                        Text("Browser tabs share one volume")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    } else if !app.isPlaying {
                        Text("Not playing")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 4)

                Text(setting.isMuted ? "Muted" : "\(Int((setting.level * 100).rounded()))%")
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(setting.isMuted ? Color.red : (setting.isNeutral ? Color.primary : tint))
                    .lineLimit(1)
                    .onTapGesture(count: 2) { mixer.reset(app.id) }
                    .help("Double-click to reset to 100 %")

                Button {
                    mixer.toggleMute(app.id)
                } label: {
                    Image(systemName: setting.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(setting.isMuted ? Color.red : Color.secondary)
                        .frame(width: 22, height: 22)
                        .background((setting.isMuted ? Color.red : Color.primary).opacity(0.10), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(PKPressStyle())
                .disabled(!supported)
                .help(setting.isMuted ? "Unmute \(app.name)" : "Mute \(app.name)")
            }

            Slider(value: Binding(
                get: { Double(setting.level) },
                set: { mixer.setLevel(Float($0), for: app.id) }
            ), in: 0...Double(AppVolumeMixer.maximumLevel))
            .controlSize(.mini)
            .tint(tint)
            .disabled(!supported)
            .opacity(setting.isMuted ? 0.5 : 1)
            .help("0–150 %. Snaps to 100 % near the middle.")
        }
        .opacity(app.isPlaying || !setting.isNeutral ? 1 : 0.7)
    }

    private func levelColor(_ setting: AppVolumeSetting) -> Color {
        if setting.level > 1.005 { return .orange }
        if setting.level < 0.995 { return .blue }
        return .green
    }
}

/// A small coloured note with an icon.
private struct AudioNote: View {
    let symbol: String
    let color: Color
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
