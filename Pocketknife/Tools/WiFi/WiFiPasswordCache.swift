import Foundation
import Security
import PocketknifeKit

/// Pocketknife's own copy of Wi-Fi passwords, kept in the user's login keychain.
///
/// macOS stores Wi-Fi passwords in the System keychain, which asks for an admin password
/// on every read. After the first successful read, Pocketknife saves the password here
/// (encrypted, readable only by Pocketknife) together with macOS's "last changed" stamp
/// for that password. When the stamp changes, the copy is stale and gets read again.
enum WiFiPasswordCache {
    struct Entry {
        let password: String
        /// macOS's modification stamp for its own copy when this one was saved (nil = unknown).
        let stamp: String?
    }

    private static let service = "com.sambhavrijal.Pocketknife.wifi-passwords"

    private static func query(for ssid: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let ssid {
            query[kSecAttrAccount as String] = ssid
        }
        return query
    }

    static func entry(for ssid: String) -> Entry? {
        var query = query(for: ssid)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let item = result as? [String: Any],
              let data = item[kSecValueData as String] as? Data,
              let password = String(data: data, encoding: .utf8)
        else { return nil }
        let stamp = (item[kSecAttrComment as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return Entry(password: password, stamp: stamp)
    }

    static func save(_ password: String, stamp: String?, for ssid: String) {
        let data = Data(password.utf8)
        let changes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrComment as String: stamp ?? "",
        ]
        let status = SecItemUpdate(query(for: ssid) as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(for: ssid)
            item.merge(changes) { _, new in new }
            item[kSecAttrLabel as String] = "Pocketknife Wi-Fi: \(ssid)"
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    static func remove(_ ssid: String) {
        SecItemDelete(query(for: ssid) as CFDictionary)
    }

    /// Deletes every saved Wi-Fi password. Returns how many were removed.
    @discardableResult
    static func removeAll() -> Int {
        var removed = 0
        // The file-based keychain may delete one match per call, so repeat until none are left.
        while removed < 1000, SecItemDelete(query(for: nil) as CFDictionary) == errSecSuccess {
            removed += 1
        }
        return removed
    }
}
