import Foundation

/// A Nostr event as JSON gives it. A rumor has no signature.
public struct NostrEvent: Decodable, Equatable, Sendable {
    public let id: String?
    public let pubkey: String
    public let createdAt: Int
    public let kind: Int
    public let tags: [[String]]
    public let content: String

    enum CodingKeys: String, CodingKey {
        case id, pubkey, kind, tags, content
        case createdAt = "created_at"
    }

    public init(id: String? = nil, pubkey: String, createdAt: Int, kind: Int, tags: [[String]], content: String) {
        self.id = id
        self.pubkey = pubkey
        self.createdAt = createdAt
        self.kind = kind
        self.tags = tags
        self.content = content
    }

    /// The second element of each tag named [name].
    func values(of name: String) -> [String] {
        tags.compactMap { $0.count > 1 && $0[0] == name ? $0[1] : nil }
    }

    static func from(json: String) throws -> NostrEvent {
        try JSONDecoder().decode(NostrEvent.self, from: Data(json.utf8))
    }
}

enum GiftWrapError: Error {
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

    private static func decrypt(_ payload: String, from author: String, secret: [UInt8]) throws -> String {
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
