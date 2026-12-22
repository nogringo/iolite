import CryptoKit
import Foundation
import P256K

enum Nip44Error: Error {
    case invalidKey
    case invalidPayload
    case unknownVersion
    case invalidMac
    case invalidPadding
}

/// NIP-44 version 2, to read what others encrypted.
enum Nip44 {
    static func conversationKey(secret: [UInt8], publicKey: [UInt8]) throws -> [UInt8] {
        guard secret.count == 32, publicKey.count == 32 else { throw Nip44Error.invalidKey }
        let shared: [UInt8]
        do {
            let mine = try P256K.KeyAgreement.PrivateKey(dataRepresentation: secret)
            // the even point of the x-only key, as BIP-340 lifts it
            let theirs = try P256K.KeyAgreement.PublicKey(
                dataRepresentation: [0x02] + publicKey, format: .compressed)
            shared = mine.sharedSecretFromKeyAgreement(with: theirs, format: .compressed)
                .withUnsafeBytes { Array($0.dropFirst()) }
        } catch {
            throw Nip44Error.invalidKey
        }
        let key = HKDF<CryptoKit.SHA256>.extract(
            inputKeyMaterial: SymmetricKey(data: shared), salt: Array("nip44-v2".utf8))
        return Array(key)
    }

    static func messageKeys(conversationKey: [UInt8], nonce: [UInt8])
        -> (chachaKey: [UInt8], chachaNonce: [UInt8], hmacKey: [UInt8])
    {
        let keys = HKDF<CryptoKit.SHA256>.expand(
            pseudoRandomKey: SymmetricKey(data: conversationKey), info: nonce, outputByteCount: 76
        ).withUnsafeBytes { Array($0) }
        return (Array(keys[0..<32]), Array(keys[32..<44]), Array(keys[44..<76]))
    }

    static func paddedLength(_ length: Int) -> Int {
        if length <= 32 { return 32 }
        let nextPower = 1 << (Int.bitWidth - (length - 1).leadingZeroBitCount)
        let chunk = nextPower <= 256 ? 32 : nextPower / 8
        return chunk * ((length - 1) / chunk + 1)
    }

    static func decrypt(_ payload: String, conversationKey: [UInt8]) throws -> String {
        if payload.hasPrefix("#") { throw Nip44Error.unknownVersion }
        guard (132...87472).contains(payload.count), let data = Data(base64Encoded: payload) else {
            throw Nip44Error.invalidPayload
        }
        let bytes = [UInt8](data)
        guard (99...65603).contains(bytes.count) else { throw Nip44Error.invalidPayload }
        guard bytes[0] == 2 else { throw Nip44Error.unknownVersion }
        let nonce = Array(bytes[1..<33])
        let ciphertext = Array(bytes[33..<(bytes.count - 32)])
        let mac = Array(bytes[(bytes.count - 32)...])

        let keys = messageKeys(conversationKey: conversationKey, nonce: nonce)
        guard HMAC<CryptoKit.SHA256>.isValidAuthenticationCode(
            mac, authenticating: nonce + ciphertext, using: SymmetricKey(data: keys.hmacKey))
        else { throw Nip44Error.invalidMac }

        let padded = ChaCha20.xor(ciphertext, key: keys.chachaKey, nonce: keys.chachaNonce)
        guard padded.count >= 2 else { throw Nip44Error.invalidPadding }
        let length = Int(padded[0]) << 8 | Int(padded[1])
        guard length > 0, padded.count == 2 + paddedLength(length),
            let text = String(bytes: padded[2..<(2 + length)], encoding: .utf8)
        else { throw Nip44Error.invalidPadding }
        return text
    }
}
