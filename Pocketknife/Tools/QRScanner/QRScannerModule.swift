import SwiftUI
import PocketknifeKit

@MainActor
final class QRScannerModule: PocketknifeModule {
    let id = "scanQR"
    let name = "Scan QR"
    let summary = "Read a QR code with the camera"
    let symbol = "qrcode.viewfinder"
    let color: Color = .indigo

    var tools: [ToolDescriptor] {
        [ToolDescriptor(id: .scanQR, title: name, summary: summary, symbol: symbol,
                        group: .capture, tint: color, requiredPermissions: [.camera]) { _ in
            QRScannerWindow.show(joinMode: false)
        }]
    }
}
