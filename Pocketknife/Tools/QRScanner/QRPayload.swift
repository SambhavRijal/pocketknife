import Foundation
import PocketknifeKit

/// What a scanned QR code contains.
enum QRPayload {
    case wifi(ssid: String, password: String?, security: WiFiSecurity, hidden: Bool)
    case url(URL)
    case text(String)

    static func parse(_ raw: String) -> QRPayload {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.uppercased().hasPrefix("WIFI:"), let wifi = parseWiFi(trimmed) {
            return wifi
        }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           ["http", "https", "mailto", "tel", "sms", "facetime"].contains(scheme) || url.host != nil {
            return .url(url)
        }
        return .text(raw)
    }

    /// Parses `WIFI:T:WPA;S:My Network;P:secret;H:false;;` (with backslash escapes).
    private static func parseWiFi(_ string: String) -> QRPayload? {
        var fields: [String: String] = [:]
        var current = ""
        var escaping = false

        func flush() {
            if let colon = current.firstIndex(of: ":") {
                let key = String(current[..<colon]).uppercased()
                let value = String(current[current.index(after: colon)...])
                if fields[key] == nil { fields[key] = value }
            }
            current = ""
        }

        for character in string.dropFirst(5) {
            if escaping {
                current.append(character)
                escaping = false
            } else if character == "\\" {
                escaping = true
            } else if character == ";" {
                flush()
            } else {
                current.append(character)
            }
        }
        flush()

        guard let ssid = fields["S"], !ssid.isEmpty else { return nil }
        let security = WiFiSecurity(qrType: fields["T"] ?? "WPA")
        let password = fields["P"].flatMap { $0.isEmpty ? nil : $0 }
        return .wifi(
            ssid: ssid,
            password: security == .open ? nil : password,
            security: security,
            hidden: fields["H"]?.lowercased() == "true"
        )
    }
}
