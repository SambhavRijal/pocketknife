import AppKit
import Observation
import SwiftUI
import PocketknifeKit

@MainActor
enum WiFiPasswordWindow {
    static let id = "wifi-password"

    static func show() {
        ToolWindows.shared.show(id: id, title: "Wi-Fi Password", content: WiFiPasswordView())
    }
}

@Observable
@MainActor
final class WiFiPasswordModel {
    private(set) var networks: [String] = []
    private(set) var currentSSID: String?
    var selectedSSID = ""
    private(set) var password: String?
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var loaded = false
    /// The password came from Pocketknife's saved copy, not a fresh read from macOS.
    private(set) var isFromCache = false
    /// macOS had a newer password than the saved copy, so it was read again.
    private(set) var wasRefreshedBecauseChanged = false
    var isRevealed = false

    @ObservationIgnored private var securities: [String: WiFiSecurity] = [:]

    var security: WiFiSecurity {
        securities[selectedSSID] ?? .wpa
    }

    var qrImage: NSImage? {
        guard !selectedSSID.isEmpty else { return nil }
        if security == .open {
            return WiFiService.qrImage(for: WiFiService.qrPayload(ssid: selectedSSID, password: nil, security: .open))
        }
        guard let password else { return nil }
        return WiFiService.qrImage(for: WiFiService.qrPayload(ssid: selectedSSID, password: password, security: security))
    }

    func load() {
        let current = WiFiService.currentNetwork()
        let saved = WiFiService.savedNetworks()
        currentSSID = current?.ssid

        for network in saved {
            securities[network.ssid] = network.security
        }
        var list = saved.map(\.ssid)
        if let current {
            securities[current.ssid] = current.security
            list.removeAll { $0 == current.ssid }
            list.insert(current.ssid, at: 0)
        }
        networks = list
        loaded = true

        if list.isEmpty {
            errorMessage = "No saved Wi-Fi networks found."
        } else if selectedSSID.isEmpty {
            selectedSSID = list[0] // triggers fetchPassword via onChange
        }
    }

    /// Uses the saved copy when there is one (no prompt); `refresh` reads it from macOS again.
    func fetchPassword(refresh: Bool = false) async {
        let ssid = selectedSSID
        guard !ssid.isEmpty else { return }
        password = nil
        errorMessage = nil
        isRevealed = false
        isFromCache = false
        wasRefreshedBecauseChanged = false

        guard security != .open else { return }

        isLoading = true
        let currentStamp = await WiFiService.passwordStamp(for: ssid)

        if !refresh, let saved = WiFiPasswordCache.entry(for: ssid) {
            // Use the saved copy unless macOS's own copy has changed since it was saved.
            // If macOS's stamp can't be read at all, trust the saved copy (Re-read is still there).
            let unchanged = currentStamp == nil || saved.stamp == currentStamp
            if unchanged {
                if ssid == selectedSSID {
                    password = saved.password
                    isFromCache = true
                    isLoading = false
                }
                return
            }
            wasRefreshedBecauseChanged = true
        }

        do {
            let value = try await WiFiService.password(for: ssid)
            WiFiPasswordCache.save(value, stamp: currentStamp, for: ssid)
            if ssid == selectedSSID { password = value }
        } catch {
            if ssid == selectedSSID { errorMessage = error.localizedDescription }
        }
        if ssid == selectedSSID { isLoading = false }
    }

    func copyPassword() {
        guard let password else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(password, forType: .string)
        // Mark it concealed (nspasteboard.org) so clipboard history, ours included, doesn't
        // save the password to disk.
        NSPasteboard.general.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        Toast.shared.show("Copied password", message: "for “\(selectedSSID)”", symbol: "key.fill")
    }

    func copyQRImage() {
        guard let qrImage else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([qrImage])
        Toast.shared.show("Copied QR code", message: "Paste it into a message or document.", symbol: "qrcode")
    }
}

struct WiFiPasswordView: View {
    @State private var model = WiFiPasswordModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            field("Network") {
                Picker("Network", selection: $model.selectedSSID) {
                    ForEach(model.networks, id: \.self) { ssid in
                        Text(ssid == model.currentSSID ? "\(ssid) (connected)" : ssid).tag(ssid)
                    }
                }
                .labelsHidden()
                .disabled(model.networks.isEmpty)
            }

            field("Password") {
                HStack(spacing: 6) {
                    passwordText
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                    Button {
                        model.isRevealed.toggle()
                    } label: {
                        Image(systemName: model.isRevealed ? "eye.slash" : "eye")
                    }
                    .disabled(model.password == nil)
                    .help(model.isRevealed ? "Hide password" : "Show password")
                    .accessibilityLabel(model.isRevealed ? "Hide password" : "Show password")

                    Button {
                        model.copyPassword()
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .disabled(model.password == nil)
                    .help("Copy password")
                    .accessibilityLabel("Copy password")
                }
            }

            if model.wasRefreshedBecauseChanged && model.password != nil {
                Label("The saved password changed on this Mac, so Pocketknife read it again.", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if model.isFromCache {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield")
                    Text("Saved in Pocketknife, so no password prompt.")
                    Spacer()
                    Button("Re-read from Mac") { Task { await model.fetchPassword(refresh: true) } }
                        .buttonStyle(.link)
                        .help("Read the password from macOS again, e.g. after it changed")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if model.errorMessage != nil && !model.isLoading && !model.selectedSSID.isEmpty {
                Button("Try Again") { Task { await model.fetchPassword() } }
                    .controlSize(.small)
            }

            qrSection

            HStack {
                Button("Copy QR Image") { model.copyQRImage() }
                    .disabled(model.qrImage == nil)
                Spacer()
                Button("Done") { ToolWindows.shared.close(WiFiPasswordWindow.id) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { if !model.loaded { model.load() } }
        .onChange(of: model.selectedSSID) {
            Task { await model.fetchPassword() }
        }
    }

    @ViewBuilder
    private var passwordText: some View {
        if model.isLoading {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Waiting for your Mac password…")
                    .foregroundStyle(.secondary)
            }
        } else if let password = model.password {
            Text(model.isRevealed ? password : String(repeating: "•", count: min(max(password.count, 8), 18)))
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
        } else if model.security == .open && !model.selectedSSID.isEmpty {
            Text("No password (open network)")
                .foregroundStyle(.secondary)
        } else {
            Text(model.errorMessage ?? "–")
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private var qrSection: some View {
        VStack(spacing: 8) {
            if let image = model.qrImage {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 200, height: 200)
                    .padding(8)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityLabel("Wi-Fi join QR code for \(model.selectedSSID)")
                Text("Scan with a phone camera to join “\(model.selectedSSID)”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .frame(width: 216, height: 216)
                    .overlay(
                        Text("The QR code appears once the password is loaded.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding()
                    )
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            content()
        }
    }
}
