import SwiftUI
import PocketknifeKit

/// Wi-Fi Password (show the saved password + join QR) and Join via QR (scan and join).
@MainActor
final class WiFiModule: PocketknifeModule {
    let id = "wifi"
    let name = "Wi-Fi"
    let summary = "See saved Wi-Fi passwords and join networks from a QR code"
    let symbol = "wifi"
    let color: Color = .blue

    var tools: [ToolDescriptor] {
        [
            ToolDescriptor(id: .wifiPassword, title: "Wi-Fi Password",
                           summary: "Show the saved password and a join QR code", symbol: "wifi",
                           group: .wifi, tint: .blue, requiredPermissions: [.location]) { _ in
                WiFiPasswordWindow.show()
            },
            ToolDescriptor(id: .joinWiFi, title: "Join via QR",
                           summary: "Scan a Wi-Fi QR code with the camera and join", symbol: "qrcode",
                           group: .wifi, tint: .cyan, requiredPermissions: [.camera, .location]) { _ in
                QRScannerWindow.show(joinMode: true)
            },
        ]
    }
}
