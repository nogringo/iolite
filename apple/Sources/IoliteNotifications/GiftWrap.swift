import CryptoKit
import Foundation
import P256K

/// A Nostr event as JSON gives it. A rumor has no signature.
public struct NostrEvent: Decodable, Equatable, Sendable {
    public let id: String?
    public let pubkey: String
    public let createdAt: Int
    public let kind: Int
    public let tags: [[String]]
    public let content: String
    public let sig: String?

    enum CodingKeys: String, CodingKey {
        case id, pubkey, kind, tags, content, sig
        case createdAt = "created_at"
    }

    public init(
        id: String? = nil, pubkey: String, createdAt: Int, kind: Int, tags: [[String]], content: String,
        sig: String? = nil
    ) {
        self.id = id
        self.pubkey = pubkey
        self.createdAt = createdAt
        self.kind = kind
        self.tags = tags
        self.content = content
        self.sig = sig
    }

    /// The second element of each tag named [name].
    func values(of name: String) -> [String] {
        tags.compactMap { $0.count > 1 && $0[0] == name ? $0[1] : nil }
    }

    static func from(json: String) throws -> NostrEvent {
        try JSONDecoder().decode(NostrEvent.self, from: Data(json.utf8))
    }

    /// From what JSONSerialization or a push gives.
    static func from(object: Any) throws -> NostrEvent {
        guard JSONSerialization.isValidJSONObject(object) else { throw GiftWrapError.notAnEvent }
        return try JSONDecoder().decode(
            NostrEvent.self, from: JSONSerialization.data(withJSONObject: object))
    }
}

/// NIP-01: what names an event, and who signed it.
extension NostrEvent {
    var hash: CryptoKit.SHA256.Digest {
        let tags = tags.map { "[\($0.map(Self.quoted).joined(separator: ","))]" }.joined(separator: ",")
        let text =
            "[0,\(Self.quoted(pubkey)),\(createdAt),\(kind),[\(tags)],\(Self.quoted(content))]"
        return CryptoKit.SHA256.hash(data: Data(text.utf8))
    }

    /// Whether [pubkey] signed it as it is.
    var isSigned: Bool {
        guard let id, let sig, let signature = Hex.decode(sig), signature.count == 64,
            let author = Hex.decode(pubkey), author.count == 32
        else { return false }
        let hash = Array(self.hash)
        guard Hex.encode(hash) == id,
            let signature = try? P256K.Schnorr.SchnorrSignature(dataRepresentation: signature),
            let author = try? P256K.Schnorr.XonlyKey(dataRepresentation: author)
        else { return false }
        return author.isValid(signature, for: hash)
    }

    static func signed(by secret: [UInt8], createdAt: Int, kind: Int, tags: [[String]], content: String)
        throws -> NostrEvent
    {
        let key = try P256K.Schnorr.PrivateKey(dataRepresentation: secret)
        let pubkey = Hex.encode(key.xonly.dataRepresentation)
        let bare = NostrEvent(pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags, content: content)
        let hash = Array(bare.hash)
        return NostrEvent(
            id: Hex.encode(hash), pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags,
            content: content, sig: Hex.encode(try key.signature(message: hash).dataRepresentation))
    }

    var json: [String: Any] {
        var json: [String: Any] = [
            "pubkey": pubkey, "created_at": createdAt, "kind": kind, "tags": tags, "content": content,
        ]
        json["id"] = id
        json["sig"] = sig
        return json
    }

    /// Only what NIP-01 names is escaped.
    private static func quoted(_ text: String) -> String {
        var quoted = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": quoted += "\\\""
            case "\\": quoted += "\\\\"
            case "\n": quoted += "\\n"
            case "\r": quoted += "\\r"
            case "\t": quoted += "\\t"
            case "\u{08}": quoted += "\\b"
            case "\u{0C}": quoted += "\\f"
            default: quoted.unicodeScalars.append(scalar)
            }
        }
        return quoted + "\""
    }
}

enum GiftWrapError: Error {
    case notAnEvent
    case notForRecipient
    case notASeal
    case forgedRumor
}

/// NIP-59, for the recipient.
enum GiftWrap {
    static let wrapKind = 1059
    static let sealKind = 13

    /// The rumor [wrap] carries for [recipient], who holds [secret]. Only the
    /// author of the seal could have encrypted it to the recipient, so its
    /// signature adds nothing to who wrote.
    static func open(_ wrap: NostrEvent, recipient: String, secret: [UInt8]) throws -> NostrEvent {
        guard wrap.kind == wrapKind, wrap.values(of: "p").contains(recipient) else {
            throw GiftWrapError.notForRecipient
        }
        let seal = try NostrEvent.from(json: decrypt(wrap.content, from: wrap.pubkey, secret: secret))
        guard seal.kind == sealKind else { throw GiftWrapError.notASeal }
        let rumor = try NostrEvent.from(json: decrypt(seal.content, from: seal.pubkey, secret: secret))
        guard rumor.pubkey == seal.pubkey else { throw GiftWrapError.forgedRumor }
        return rumor
    }

    static func decrypt(_ payload: String, from author: String, secret: [UInt8]) throws -> String {
        guard let publicKey = Hex.decode(author), publicKey.count == 32 else { throw Nip44Error.invalidKey }
        let key = try Nip44.conversationKey(secret: secret, publicKey: publicKey)
        return try Nip44.decrypt(payload, conversationKey: key)
    }
}

enum Hex {
    static func decode(_ text: String) -> [UInt8]? {
        guard text.count.isMultiple(of: 2) else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(text.count / 2)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes
    }

    static func encode<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
