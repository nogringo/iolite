import CryptoKit
import Foundation
import IoliteShared

enum WebPushError: Error {
    case notOneRecord
    case invalidPadding
}

/// The encryption of Web Push (RFC 8291), which nostr-push-server also uses for
/// what goes through Apple.
enum WebPush {
    /// The message of a push, nil when it is not for [keys].
    static func open(_ encrypted: String, with keys: PushKeys) -> [AnyHashable: Any]? {
        guard let body = Data(base64URLEncoded: encrypted), let message = try? decrypt(body, with: keys)
        else { return nil }
        return (try? JSONSerialization.jsonObject(with: message)) as? [AnyHashable: Any]
    }

    static func decrypt(_ body: Data, with keys: PushKeys) throws -> Data {
        // RFC 8188: a salt, the size of the records, and the key of the sender
        let bytes = [UInt8](body)
        guard bytes.count > 21 + 65 + 16, bytes[20] == 65 else { throw WebPushError.notOneRecord }
        let salt = bytes[0..<16]
        let recordSize = bytes[16..<20].reduce(0) { $0 << 8 | Int($1) }
        let sender = Data(bytes[21..<86])
        let record = bytes[86...]
        guard record.count <= recordSize else { throw WebPushError.notOneRecord }

        let shared = try keys.secret.sharedSecretFromKeyAgreement(
            with: P256.KeyAgreement.PublicKey(x963Representation: sender))
        let input = shared.hkdfDerivedSymmetricKey(
            using: CryptoKit.SHA256.self, salt: keys.auth,
            sharedInfo: Data("WebPush: info\0".utf8) + keys.publicKey + sender, outputByteCount: 32)
        func derive(_ name: String, _ count: Int) -> SymmetricKey {
            HKDF<CryptoKit.SHA256>.deriveKey(
                inputKeyMaterial: input, salt: salt, info: Data("Content-Encoding: \(name)\0".utf8),
                outputByteCount: count)
        }
        let nonce = try derive("nonce", 12).withUnsafeBytes { try AES.GCM.Nonce(data: $0) }
        let padded = try AES.GCM.open(
            AES.GCM.SealedBox(nonce: nonce, ciphertext: record.dropLast(16), tag: record.suffix(16)),
            using: derive("aes128gcm", 16))

        // the last record ends with a 2, then any number of zeros
        guard let end = padded.lastIndex(where: { $0 != 0 }), padded[end] == 2 else {
            throw WebPushError.invalidPadding
        }
        return padded[..<end]
    }
}
