import Foundation
import IoliteShared

/// What a push of nostr-push-server brings.
enum Push {
    case event(NostrEvent)
    /// An event too large to come along.
    case id(String, relay: String, kind: Int?)
    /// The messages the user missed, or something of a newer push server.
    case other

    /// [keys] gives those of this device, asked only for an encrypted push. One
    /// in clear comes from an older subscription or push server.
    init(_ userInfo: [AnyHashable: Any], keys: () -> PushKeys?) {
        var message = userInfo
        if let encrypted = userInfo["encrypted"] as? String {
            message = keys().flatMap { WebPush.open(encrypted, with: $0) } ?? [:]
        }
        if let event = message["event"].flatMap({ try? NostrEvent.from(object: $0) }) {
            self = .event(event)
        } else if let id = message["id"] as? String, let relay = message["relay"] as? String {
            self = .id(id, relay: relay, kind: message["kind"] as? Int)
        } else {
            self = .other
        }
    }

    var isOfCall: Bool {
        switch self {
        case .event(let event): event.kind == CallSignal.wrapKind
        case .id(_, _, let kind): kind == CallSignal.wrapKind
        case .other: false
        }
    }
}

/// Finds the call a push rings for, by the rules of lib/src/calls/calls.dart.
struct IncomingCall {
    let book: Book
    /// The key of an identity, nil when it is not on the device.
    let secret: @Sendable (String) -> [UInt8]?
    let now: Int
    /// The gift wraps of calls a relay keeps for an identity, given its key.
    let wraps: @Sendable (_ relay: String, _ pubkey: String, _ secret: [UInt8]) async -> [NostrEvent]

    /// NIP-AC: how old an offer may be.
    static let staleAfter = 20
    /// The same when the relay says that the other did not hang up since: they
    /// wait for a minute, and the app has to start.
    static let waitsFor = 45

    /// Nil when nothing has to ring: most pushes are later steps of a call.
    func ringing(for push: Push) async -> RingingCall? {
        switch push {
        case .event(let wrap):
            for (pubkey, identity) in book.identities where wrap.values(of: "p").contains(pubkey) {
                guard let secret = secret(pubkey) else { continue }
                return offer(in: wrap, to: pubkey, identity, secret, lasts: Self.staleAfter)
            }
            return nil
        case .id(let id, let relay, _):
            return await withTaskGroup(of: RingingCall?.self) { group in
                for (pubkey, identity) in book.identities {
                    // the push server does not choose where an identity logs in
                    guard let known = identity.relays.first(where: { Relay.normal($0) == Relay.normal(relay) }),
                        let secret = secret(pubkey)
                    else { continue }
                    group.addTask {
                        let kept = await wraps(known, pubkey, secret)
                        guard let wrap = kept.first(where: { $0.id == id }),
                            let call = offer(in: wrap, to: pubkey, identity, secret, lasts: Self.waitsFor)
                        else { return nil }
                        let isOver = kept.contains { other in
                            guard other.id != id,
                                let signal = CallSignal.open(other, recipient: pubkey, secret: secret)
                            else { return false }
                            return ends(call.note, signal)
                        }
                        return isOver ? nil : call
                    }
                }
                for await call in group {
                    if let call { return call }
                }
                return nil
            }
        case .other:
            return nil
        }
    }

    private func offer(
        in wrap: NostrEvent, to me: String, _ identity: Book.Identity, _ secret: [UInt8], lasts: Int
    ) -> RingingCall? {
        guard let signal = CallSignal.open(wrap, recipient: me, secret: secret),
            signal.kind == .offer, signal.recipients == [me], signal.sender != me,
            signal.createdAt >= now - lasts,
            identity.known.contains(signal.sender), !identity.blocked.contains(signal.sender),
            !identity.isMuted(Notice.conversationId(of: [me, signal.sender]), now: now)
        else { return nil }
        return RingingCall(
            note: CallNote(id: signal.callId, me: me, peer: signal.sender, isVideo: signal.isVideo),
            name: identity.name(of: signal.sender),
            identity: identity.name,
            wrap: (try? JSONSerialization.data(withJSONObject: wrap.json))
                .map { String(decoding: $0, as: UTF8.self) })
    }

    /// The other hung up, or the user settled it on another device.
    private func ends(_ note: CallNote, _ signal: CallSignal) -> Bool {
        guard signal.callId == note.id else { return false }
        return switch signal.kind {
        case .hangup: signal.sender == note.peer
        case .answer, .reject: signal.sender == note.me
        default: false
        }
    }
}

extension Notice {
    /// For the call that CallKit did not take.
    static func of(_ call: RingingCall, in book: Book) -> Notice {
        .shown(Shown(
            title: call.name,
            subtitle: call.identity,
            body: call.note.isVideo ? book.strings.videoCall : book.strings.voiceCall,
            thread: "\(call.note.me):call",
            pubkey: call.note.me,
            conversation: conversationId(of: [call.note.me, call.note.peer])))
    }
}
