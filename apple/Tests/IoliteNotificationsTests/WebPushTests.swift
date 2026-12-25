import CryptoKit
import Foundation
import IoliteShared
import XCTest

@testable import IoliteNotifications

final class WebPushTests: XCTestCase {
    private let aps: [String: Any] = ["alert": ["loc-key": "NOSTR_EVENT"], "mutable-content": 1]

    /// RFC 8291, appendix A.
    private let example =
        "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN"

    private func exampleKeys() throws -> PushKeys {
        try XCTUnwrap(PushKeys(
            secret: XCTUnwrap(Data(base64URLEncoded: "q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94")),
            auth: XCTUnwrap(Data(base64URLEncoded: "BTBZMqHH6r4Tts7J_aSIgg"))))
    }

    /// As nostr-push-server encrypts to a device.
    private func encrypt(_ message: [String: Any], to keys: PushKeys, padding: Int = 0) throws -> String {
        let sender = P256.KeyAgreement.PrivateKey()
        let from = sender.publicKey.x963Representation
        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let input = try sender.sharedSecretFromKeyAgreement(with: keys.secret.publicKey)
            .hkdfDerivedSymmetricKey(
                using: CryptoKit.SHA256.self, salt: keys.auth,
                sharedInfo: Data("WebPush: info\0".utf8) + keys.publicKey + from, outputByteCount: 32)
        func derive(_ info: String, _ count: Int) -> SymmetricKey {
            HKDF<CryptoKit.SHA256>.deriveKey(
                inputKeyMaterial: input, salt: salt, info: Data(info.utf8), outputByteCount: count)
        }
        let nonce = try derive("Content-Encoding: nonce\0", 12)
            .withUnsafeBytes { try AES.GCM.Nonce(data: $0) }
        let record = try JSONSerialization.data(withJSONObject: message) + [2] + Data(count: padding)
        let sealed = try AES.GCM.seal(
            record, using: derive("Content-Encoding: aes128gcm\0", 16), nonce: nonce)
        return (salt + [0, 0, 16, 0, 65] + from + sealed.ciphertext + sealed.tag).base64URLEncodedString()
    }

    private func wrap(_ fixture: String, _ name: String) throws -> Any {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: fixture, withExtension: "json", subdirectory: "Fixtures"))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return try XCTUnwrap((json["wraps"] as? [String: Any] ?? json)[name])
    }

    func testOpensTheExampleOfTheRfc() throws {
        let keys = try exampleKeys()
        XCTAssertEqual(
            keys.publicKey.base64URLEncodedString(),
            "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4")
        let message = try WebPush.decrypt(XCTUnwrap(Data(base64URLEncoded: example)), with: keys)
        XCTAssertEqual(String(decoding: message, as: UTF8.self), "When I grow up, I want to be a watermelon")
    }

    func testRefusesWhatWasChangedOrCut() throws {
        let keys = try exampleKeys()
        let body = try XCTUnwrap(Data(base64URLEncoded: example))
        // the salt, the public key of the sender, the message
        for index in [0, 40, body.count - 1] {
            var changed = body
            changed[index] ^= 1
            XCTAssertThrowsError(try WebPush.decrypt(changed, with: keys), "\(index)")
        }
        for count in [0, 20, 86, 102, body.count - 1] {
            XCTAssertThrowsError(try WebPush.decrypt(body.prefix(count), with: keys), "\(count)")
        }
        XCTAssertThrowsError(try WebPush.decrypt(body, with: PushKeys()))
    }

    func testOpensWhatThePushServerEncrypts() throws {
        let keys = PushKeys()
        for (fixture, name, isOfCall) in [("wraps", "text", false), ("calls", "offer", true)] {
            let event = try wrap(fixture, name)
            let encrypted = try encrypt(["event": event], to: keys, padding: isOfCall ? 7 : 0)
            let push = Push(["aps": aps, "encrypted": encrypted], keys: { keys })
            guard case .event(let opened) = push else { return XCTFail(name) }
            XCTAssertEqual(opened.id, try NostrEvent.from(object: event).id)
            XCTAssertEqual(push.isOfCall, isOfCall)
        }

        let named = try encrypt(["id": "a", "relay": "wss://relay.example", "kind": 21059], to: keys)
        let push = Push(["aps": aps, "encrypted": named], keys: { keys })
        guard case .id("a", relay: "wss://relay.example", kind: 21059) = push else { return XCTFail() }
    }

    func testOnlySaysThatAMessageCameWhenItCannotOpenIt() throws {
        let encrypted = try encrypt(["event": wrap("wraps", "text")], to: PushKeys())
        for (encrypted, keys) in [(encrypted, nil), (encrypted, PushKeys()), ("not base64url!", PushKeys())] {
            let push = Push(["aps": aps, "encrypted": encrypted], keys: { keys })
            guard case .other = push else { return XCTFail() }
        }
    }

    func testAPushInClearAsksForNoKeys() throws {
        let push = Push(
            ["aps": aps, "event": try wrap("wraps", "text")],
            keys: {
                XCTFail("asked")
                return nil
            })
        guard case .event = push else { return XCTFail() }
    }
}
