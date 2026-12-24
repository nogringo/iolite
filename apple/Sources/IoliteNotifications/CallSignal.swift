import Foundation

/// One step of a call, as lib/src/calls/call_signals.dart (NIP-AC).
struct CallSignal {
    enum Kind: Int {
        case offer = 25050
        case answer, candidate, hangup, reject, renegotiate
    }

    static let wrapKind = 21059

    let kind: Kind
    let sender: String
    let callId: String
    let recipients: Set<String>
    let createdAt: Int
    let isVideo: Bool

    init?(_ event: NostrEvent) {
        guard let kind = Kind(rawValue: event.kind),
            let callId = event.values(of: "call-id").first, !callId.isEmpty
        else { return nil }
        self.kind = kind
        sender = event.pubkey
        self.callId = callId
        recipients = Set(event.values(of: "p"))
        createdAt = event.createdAt
        isVideo = event.values(of: "call-type").first == "video"
    }

    /// What [wrap] tells [recipient], who holds [secret]. Nil when it holds no
    /// step of a call, or one its author did not sign: it has no seal.
    static func open(_ wrap: NostrEvent, recipient: String, secret: [UInt8]) -> CallSignal? {
        guard wrap.kind == wrapKind, wrap.values(of: "p").contains(recipient),
            let json = try? GiftWrap.decrypt(wrap.content, from: wrap.pubkey, secret: secret),
            let event = try? NostrEvent.from(json: json), event.isSigned
        else { return nil }
        return CallSignal(event)
    }
}
