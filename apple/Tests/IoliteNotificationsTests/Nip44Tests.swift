import Foundation
import XCTest

@testable import IoliteNotifications

func bytes(_ hex: String) -> [UInt8] {
    var result = [UInt8]()
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        result.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return result
}

func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

/// The vectors of NIP-44, as its repository gives them.
final class Nip44Tests: XCTestCase {
    private var v2: [String: Any] = [:]

    override func setUpWithError() throws {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "nip44.vectors", withExtension: "json", subdirectory: "Fixtures"))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        v2 = json["v2"] as! [String: Any]
    }

    private func vectors(_ validity: String, _ name: String) -> [[String: Any]] {
        (v2[validity] as! [String: Any])[name] as! [[String: Any]]
    }

    func testConversationKeys() throws {
        for vector in vectors("valid", "get_conversation_key") {
            let key = try Nip44.conversationKey(
                secret: bytes(vector["sec1"] as! String), publicKey: bytes(vector["pub2"] as! String))
            XCTAssertEqual(hex(key), vector["conversation_key"] as! String)
        }
    }

    func testRefusesInvalidKeys() {
        for vector in vectors("invalid", "get_conversation_key") {
            XCTAssertThrowsError(
                try Nip44.conversationKey(
                    secret: bytes(vector["sec1"] as! String), publicKey: bytes(vector["pub2"] as! String)),
                vector["note"] as? String ?? "")
        }
    }

    func testMessageKeys() {
        let vector = (v2["valid"] as! [String: Any])["get_message_keys"] as! [String: Any]
        let conversationKey = bytes(vector["conversation_key"] as! String)
        for keys in vector["keys"] as! [[String: String]] {
            let derived = Nip44.messageKeys(conversationKey: conversationKey, nonce: bytes(keys["nonce"]!))
            XCTAssertEqual(hex(derived.chachaKey), keys["chacha_key"])
            XCTAssertEqual(hex(derived.chachaNonce), keys["chacha_nonce"])
            XCTAssertEqual(hex(derived.hmacKey), keys["hmac_key"])
        }
    }

    func testPaddedLengths() {
        let lengths = (v2["valid"] as! [String: Any])["calc_padded_len"] as! [[Int]]
        for pair in lengths {
            XCTAssertEqual(Nip44.paddedLength(pair[0]), pair[1], "\(pair[0])")
        }
    }

    func testDecrypts() throws {
        for vector in vectors("valid", "encrypt_decrypt") {
            let secret = bytes(vector["sec1"] as! String)
            let conversationKey = bytes(vector["conversation_key"] as! String)
            XCTAssertEqual(
                try Nip44.decrypt(vector["payload"] as! String, conversationKey: conversationKey),
                vector["plaintext"] as! String)
            XCTAssertEqual(secret.count, 32)
        }
    }

    func testRefusesWhatWasChanged() {
        for vector in vectors("invalid", "decrypt") {
            XCTAssertThrowsError(
                try Nip44.decrypt(
                    vector["payload"] as! String,
                    conversationKey: bytes(vector["conversation_key"] as! String)),
                vector["note"] as? String ?? "")
        }
    }
}
