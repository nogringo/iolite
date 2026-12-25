import CryptoKit
import Foundation
import Security

/// What the push server encrypts the pushes to (RFC 8291), so that Apple does
/// not read them: the app gives the public half and [auth] when it subscribes,
/// and the extension opens what comes.
public struct PushKeys: Sendable {
    public let secret: P256.KeyAgreement.PrivateKey
    public let auth: Data

    public var publicKey: Data { secret.publicKey.x963Representation }

    public init() {
        secret = P256.KeyAgreement.PrivateKey()
        auth = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    }

    public init?(secret: Data, auth: Data) {
        guard auth.count == 16, let secret = try? P256.KeyAgreement.PrivateKey(rawRepresentation: secret)
        else { return nil }
        self.secret = secret
        self.auth = auth
    }

    // apart from the keys of the identities, which `keepOnly` clears
    private static let keychain = SharedKeychain(service: "com.nogringo.iolite.push")
    private static let account = "device"

    /// Those of this device, made the first time and kept as its token is: the
    /// relays may call for long with what they were given.
    public static func ofThisDevice() throws -> PushKeys {
        if let saved = try saved() { return saved }
        let made = PushKeys()
        let status = keychain.save(made.secret.rawRepresentation + made.auth, as: account)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return made
    }

    /// Nil when the app made none yet. Throws when the keychain does not say.
    public static func saved() throws -> PushKeys? {
        guard let data = try keychain.read(account) else { return nil }
        return PushKeys(secret: data.prefix(32), auth: data.dropFirst(32))
    }
}
