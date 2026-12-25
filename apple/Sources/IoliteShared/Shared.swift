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

public struct KeychainError: LocalizedError {
    public let status: OSStatus

    public var errorDescription: String? {
        SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
    }
}

/// What the app and its extensions share in the keychain, under one name.
struct SharedKeychain: Sendable {
    let service: String

    private func query(_ account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        if let group = SharedPlaces.keychainGroup { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    /// Readable once the device was unlocked after it started: a push comes
    /// while it is locked. Never in a backup nor on another device.
    func save(_ data: Data, as account: String) -> OSStatus {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        return SecItemAdd(query(account).merging(attributes) { $1 } as CFDictionary, nil)
    }

    /// Nil when there is none.
    func read(_ account: String) throws -> Data? {
        var found: AnyObject?
        var search = query(account)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(search as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return found as? Data
    }

    func accounts() -> [String] {
        var found: AnyObject?
        var search = query(nil)
        search[kSecReturnAttributes as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitAll
        guard SecItemCopyMatching(search as CFDictionary, &found) == errSecSuccess,
            let items = found as? [[String: Any]]
        else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}

/// The keys of the identities the extension opens messages for. Only those
/// whose key is on the device and that asked for notifications: the data keys
/// never come here.
public enum IdentityKeys {
    private static let keychain = SharedKeychain(service: "com.nogringo.iolite.notifications")

    @discardableResult
    public static func save(_ secret: Data, for pubkey: String) -> OSStatus {
        keychain.save(secret, as: pubkey)
    }

    public static func secret(of pubkey: String) -> Data? {
        try? keychain.read(pubkey)
    }

    /// Forgets the keys of all but [kept].
    public static func keepOnly(_ kept: Set<String>) {
        for pubkey in keychain.accounts() where !kept.contains(pubkey) {
            keychain.delete(pubkey)
        }
    }
}

/// Which service of Apple reaches this build.
public enum PushEnvironment {
    /// A development build, which Apple reaches from its sandbox: its
    /// provisioning profile says so. One from the App Store has none. The
    /// simulator has none either, and is always reached from the sandbox.
    public static var isSandbox: Bool {
        #if targetEnvironment(simulator)
            return true
        #else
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
        #endif
    }
}
