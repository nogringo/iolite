import Foundation
import IoliteShared
import XCTest

@testable import IoliteNotifications

/// Gift wraps of calls, made by dostr: tool/make_wrap_fixture.dart.
final class IncomingCallTests: XCTestCase {
    private var wraps: [String: NostrEvent] = [:]
    private var me = ""
    private var alice = ""
    private var secret: [UInt8] = []
    private let offeredAt = 1_800_000_000
    private let relay = "wss://relay.example"

    override func setUpWithError() throws {
        func fixture(_ name: String) throws -> [String: Any] {
            let url = try XCTUnwrap(
                Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
            return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        }
        wraps = try fixture("calls").mapValues { try NostrEvent.from(object: $0) }
        let people = try fixture("wraps")
        let keys = people["me"] as! [String: String]
        me = keys["pubkey"]!
        secret = bytes(keys["secret"]!)
        alice = people["alice"] as! String
    }

    private func book(_ change: (inout Book.Identity) -> Void = { _ in }) -> Book {
        var identity = Book.Identity()
        identity.known = [alice]
        identity.names = [alice: "Alice"]
        identity.relays = [relay]
        change(&identity)
        var book = Book()
        book.identities = [me: identity]
        return book
    }

    /// The call that rings when the relay keeps [kept], the offer pushed whole
    /// or by its id.
    private func ringing(
        _ name: String = "offer", in book: Book? = nil, kept: [String] = [], isWhole: Bool = false,
        from pushed: String? = nil, after seconds: Int = 2, hasKey: Bool = true
    ) async -> RingingCall? {
        let event = wraps[name]!
        let push: Push = isWhole
            ? .event(event) : .id(event.id!, relay: pushed ?? relay, kind: 21059)
        let events = ([name] + kept).map { wraps[$0]! }
        let (me, secret, relay) = (me, secret, relay)
        return await IncomingCall(
            book: book ?? self.book(),
            secret: { $0 == me && hasKey ? secret : nil },
            now: offeredAt + seconds,
            wraps: { asked, pubkey, key in asked == relay && pubkey == me && key == secret ? events : [] }
        ).ringing(for: push)
    }

    func testRingsForWhoTheUserKnows() async throws {
        for isWhole in [true, false] {
            let found = await ringing(isWhole: isWhole)
            let call = try XCTUnwrap(found)
            XCTAssertEqual(call.name, "Alice")
            XCTAssertNil(call.identity)
            XCTAssertEqual(call.note.peer, alice)
            XCTAssertEqual(call.note.me, me)
            XCTAssertFalse(call.note.isVideo)
            XCTAssertEqual(call.note.uuid.uuidString.lowercased(), call.note.id)
            let wrap = try NostrEvent.from(json: XCTUnwrap(call.wrap))
            XCTAssertEqual(wrap, wraps["offer"])
        }
        let video = await ringing("videoOffer", in: book { $0.name = "Work" })
        XCTAssertEqual(video?.note.isVideo, true)
        XCTAssertEqual(video?.identity, "Work")
    }

    func testStaysSilentForTheOthers() async {
        let conversation = Notice.conversationId(of: [me, alice])
        for silent in [
            book { $0.known = [] },
            book { $0.blocked = [self.alice] },
            book { $0.muted = [conversation: 0] },
            Book(),
        ] {
            let call = await ringing(in: silent)
            XCTAssertNil(call)
        }
        let unreadable = await ringing(hasKey: false)
        XCTAssertNil(unreadable)
    }

    func testDoesNotRingForTheOtherSteps() async {
        for step in ["candidate", "hangup", "answerElsewhere", "rejectElsewhere"] {
            let whole = await ringing(step, isWhole: true)
            let asked = await ringing(step, kept: ["offer"])
            XCTAssertNil(whole, step)
            XCTAssertNil(asked, step)
        }
    }

    func testDoesNotRingForACallThatIsOver() async {
        for end in ["hangup", "answerElsewhere", "rejectElsewhere"] {
            let call = await ringing(kept: ["candidate", end])
            XCTAssertNil(call, end)
        }
        let going = await ringing(kept: ["candidate", "hangupOfBob"])
        XCTAssertNotNil(going, "only who calls gives up")
    }

    func testAnOldOfferNeedsTheRelayToSayThatItStands() async {
        let whole = await ringing(isWhole: true, after: 30)
        XCTAssertNil(whole)
        let asked = await ringing(after: 30)
        XCTAssertNotNil(asked)
        let late = await ringing(after: 50)
        XCTAssertNil(late)
    }

    func testOnlyLogsInWhereTheIdentityReceives() async {
        let elsewhere = await ringing(from: "wss://other.example")
        XCTAssertNil(elsewhere)
        let same = await ringing(from: "WSS://Relay.example:443/")
        XCTAssertNotNil(same)
    }

    func testReadsThePushes() {
        XCTAssertTrue(Push(["id": "a", "relay": "wss://relay.example", "kind": 21059], keys: { nil }).isOfCall)
        XCTAssertFalse(Push(["id": "a", "relay": "wss://relay.example", "kind": 1059], keys: { nil }).isOfCall)
        XCTAssertFalse(Push(["id": "a", "relay": "wss://relay.example"], keys: { nil }).isOfCall)
        XCTAssertTrue(Push(["event": wraps["offer"]!.json], keys: { nil }).isOfCall)
        XCTAssertFalse(Push(["sync": true], keys: { nil }).isOfCall)
    }

    func testRefusesWhatItsAuthorDidNotSign() throws {
        let json = try GiftWrap.decrypt(wraps["offer"]!.content, from: wraps["offer"]!.pubkey, secret: secret)
        let event = try NostrEvent.from(json: json)
        XCTAssertTrue(event.isSigned)
        for (pubkey, content, sig) in [
            (me, event.content, event.sig),
            (event.pubkey, "v=0", event.sig),
            (event.pubkey, event.content, String(repeating: "0", count: 128)),
            (event.pubkey, event.content, nil),
        ] {
            XCTAssertFalse(
                NostrEvent(
                    id: event.id, pubkey: pubkey, createdAt: event.createdAt, kind: event.kind,
                    tags: event.tags, content: content, sig: sig
                ).isSigned)
        }
    }

    func testTheAppReadsWhatTheExtensionHands() async throws {
        let found = await ringing(in: book { $0.name = "Work" })
        let call = try XCTUnwrap(found)
        XCTAssertEqual(RingingCall(payload: call.payload), call)
        var bare = call
        bare.wrap = nil
        XCTAssertEqual(RingingCall(payload: bare.payload), bare)
        XCTAssertNil(RingingCall(payload: ["note": "[]"]))

        let odd = CallNote(id: "not a uuid", me: me, peer: alice, isVideo: true)
        XCTAssertEqual(odd.uuid, CallNote(json: odd.json)?.uuid)
        XCTAssertNotEqual(odd.uuid, CallNote(id: "another", me: me, peer: alice, isVideo: true).uuid)
        XCTAssertEqual(CallNote(json: #"["one","a","b",false]"#), CallNote(id: "one", me: "a", peer: "b", isVideo: false))
    }

    func testACallRingsOnce() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "iolite.tests"))
        defer { defaults.removePersistentDomain(forName: "iolite.tests") }
        for id in 0..<30 { RungCalls.add("\(id)", in: defaults) }
        XCTAssertTrue(RungCalls.contains("29", in: defaults))
        XCTAssertFalse(RungCalls.contains("30", in: defaults))
        XCTAssertFalse(RungCalls.contains("0", in: defaults), "forgotten")
    }
}
