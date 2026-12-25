import Foundation
import Security

/// Where the app and its extensions leave what the others read. Each names the
/// App Group in its Info.plist, under `IoliteAppGroup`.
public enum SharedPlaces {
    public static var appGroup: String? {
        Bundle.main.object(forInfoDictionaryKey: "IoliteAppGroup") as? String
    }

    /// The App Group, which is also a keychain access group: a
    /// `keychain-access-groups` entitlement would move the keys
    /// flutter_secure_storage keeps where the extension can read them.
    public static var keychainGroup: String? { appGroup }

    private static func place(_ name: String) -> URL? {
        guard let appGroup else { return nil }
        return FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent(name)
    }

    /// What the notification service extension needs to word a notification, see
    /// `Book`.
    public static var bookURL: URL? { place("notifications.json") }

    /// What the share extension leaves for the app, see `Share`.
    public static var shareURL: URL? { place("share") }
}

/// The keys of the identities the extension opens messages for. Only those
/// whose key is on the device and that asked for notifications: the data keys
/// never come here.
public enum IdentityKeys {
    private static let service = "com.nogringo.iolite.notifications"

    private static func query(_ pubkey: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let pubkey { query[kSecAttrAccount as String] = pubkey }
        if let group = SharedPlaces.keychainGroup { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    /// Readable once the device was unlocked after it started: a push comes
    /// while it is locked. Never in a backup nor on another device.
    @discardableResult
    public static func save(_ secret: Data, for pubkey: String) -> OSStatus {
        let attributes: [String: Any] = [
            kSecValueData as String: secret,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query(pubkey) as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        return SecItemAdd(query(pubkey).merging(attributes) { $1 } as CFDictionary, nil)
    }

    public static func secret(of pubkey: String) -> Data? {
        var found: AnyObject?
        var search = query(pubkey)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        guard SecItemCopyMatching(search as CFDictionary, &found) == errSecSuccess else { return nil }
        return found as? Data
    }

    /// Forgets the keys of all but [kept].
    public static func keepOnly(_ kept: Set<String>) {
        var found: AnyObject?
        var search = query(nil)
        search[kSecReturnAttributes as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitAll
        guard SecItemCopyMatching(search as CFDictionary, &found) == errSecSuccess,
            let items = found as? [[String: Any]]
        else { return }
        for item in items {
            guard let pubkey = item[kSecAttrAccount as String] as? String, !kept.contains(pubkey) else {
                continue
            }
            SecItemDelete(query(pubkey) as CFDictionary)
        }
    }
}

/// Which service of Apple reaches this build.
public enum PushEnvironment {
    /// A development build, which Apple reaches from its sandbox: its
    /// provisioning profile says so. One from the App Store has none.
    public static var isSandbox: Bool {
        #if os(macOS)
            let profile = Bundle.main.bundleURL.appendingPathComponent("Contents/embedded.provisionprofile")
        #else
            let profile = Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")
        #endif
        guard let data = try? Data(contentsOf: profile) else { return false }
        // the property list sits in clear inside its signature
        let text = String(decoding: data, as: UTF8.self)
        guard let key = text.range(of: "aps-environment</key>") else { return false }
        return text[key.upperBound...].prefix(64).contains("<string>development</string>")
    }
}
