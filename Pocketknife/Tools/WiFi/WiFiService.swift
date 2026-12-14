import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreWLAN
import PocketknifeKit

enum WiFiSecurity: String {
    case wpa = "WPA"
    case wep = "WEP"
    case open = "nopass"

    var title: String {
        switch self {
        case .wpa: "WPA/WPA2/WPA3"
        case .wep: "WEP"
        case .open: "Open (no password)"
        }
    }

    init(_ security: CWSecurity) {
        switch security {
        case .none: self = .open
        case .WEP, .dynamicWEP: self = .wep
        default: self = .wpa
        }
    }

    /// From the `T:` field of a Wi-Fi QR code.
    init(qrType: String) {
        switch qrType.uppercased() {
        case "WEP": self = .wep
        case "NOPASS", "": self = .open
        default: self = .wpa
        }
    }
}

struct WiFiNetwork: Hashable {
    let ssid: String
    let security: WiFiSecurity
}

enum WiFiError: LocalizedError {
    case noInterface
    case passwordUnavailable(status: Int32)
    case networkNotFound(String)

    var errorDescription: String? {
        switch self {
        case .noInterface:
            "This Mac has no Wi-Fi interface."
        case .passwordUnavailable(let status) where status == 44:
            "No saved password for this network in your keychain."
        case .passwordUnavailable:
            "macOS didn't share the password (the prompt was cancelled or denied)."
        case .networkNotFound(let ssid):
            "“\(ssid)” isn't in range right now."
        }
    }
}

enum WiFiService {
    private static var interface: CWInterface? {
        CWWiFiClient.shared().interface()
    }

    /// Current network. The SSID is only readable with Location Services access (macOS 14+).
    static func currentNetwork() -> WiFiNetwork? {
        guard let interface, let ssid = interface.ssid(), !ssid.isEmpty else { return nil }
        return WiFiNetwork(ssid: ssid, security: WiFiSecurity(interface.security()))
    }

    /// Networks this Mac remembers, most preferred first.
    static func savedNetworks() -> [WiFiNetwork] {
        var networks: [WiFiNetwork] = []

        if let profiles = interface?.configuration()?.networkProfiles.array as? [CWNetworkProfile] {
            networks = profiles.compactMap { profile in
                guard let ssid = profile.ssid, !ssid.isEmpty else { return nil }
                return WiFiNetwork(ssid: ssid, security: WiFiSecurity(profile.security))
            }
        }

        // Fallback: networksetup lists preferred networks without extra permissions.
        if networks.isEmpty, let name = interface?.interfaceName {
            let output = run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", name])
            networks = output
                .split(separator: "\n")
                .dropFirst() // "Preferred networks on en0:"
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .map { WiFiNetwork(ssid: $0, security: .wpa) }
        }

        var seen = Set<String>()
        return networks.filter { seen.insert($0.ssid).inserted }
    }

    /// Reads a saved password from the System keychain. macOS asks for an admin password.
    static func password(for ssid: String) async throws -> String {
        try await Task.detached(priority: .utility) {
            let process = Process()
            process.qualityOfService = .utility // matches the waiting task: no priority inversion
            process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
            process.arguments = ["find-generic-password", "-D", "AirPort network password", "-a", ssid, "-w"]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            let password = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .newlines) ?? ""
            guard process.terminationStatus == 0, !password.isEmpty else {
                throw WiFiError.passwordUnavailable(status: process.terminationStatus)
            }
            return password
        }.value
    }

    /// When macOS last changed its saved password for this network, read from the keychain
    /// item's attributes only (no `-w`), so no admin prompt. `nil` if it can't be read.
    static func passwordStamp(for ssid: String) async -> String? {
        await Task.detached(priority: .utility) {
            let output = run("/usr/bin/security", ["find-generic-password", "-D", "AirPort network password", "-a", ssid], includeErrors: true)
            return output
                .split(separator: "\n")
                .first { $0.contains("\"mdat\"") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }.value
    }

    /// Scans for the network and joins it. Takes a few seconds.
    static func join(ssid: String, password: String?) async throws {
        try await Task.detached(priority: .utility) {
            guard let interface = CWWiFiClient.shared().interface() else { throw WiFiError.noInterface }
            let networks = try interface.scanForNetworks(withName: ssid)
            guard let network = networks.first(where: { $0.ssid == ssid }) ?? networks.first else {
                throw WiFiError.networkNotFound(ssid)
            }
            try interface.associate(to: network, password: password)
        }.value
    }

    // MARK: - QR codes

    /// Standard Wi-Fi QR format that iOS and Android cameras understand.
    static func qrPayload(ssid: String, password: String?, security: WiFiSecurity, hidden: Bool = false) -> String {
        var payload = "WIFI:T:\(security.rawValue);S:\(escape(ssid));"
        if security != .open, let password {
            payload += "P:\(escape(password));"
        }
        if hidden {
            payload += "H:true;"
        }
        return payload + ";"
    }

    static func qrImage(for payload: String, scale: CGFloat = 12) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
              let cgImage = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width, height: output.extent.height))
    }

    private static func escape(_ value: String) -> String {
        var escaped = ""
        for character in value {
            if "\\;,:\"".contains(character) {
                escaped.append("\\")
            }
            escaped.append(character)
        }
        return escaped
    }

    private static func run(_ path: String, _ arguments: [String], includeErrors: Bool = false) -> String {
        let process = Process()
        process.qualityOfService = .utility // matches the waiting task: no priority inversion
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = includeErrors ? pipe : Pipe()
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
