import Foundation
import XCTest

@testable import IoliteNotifications

/// Gift wraps made by dostr, as iolite sends them: tool/make_wrap_fixture.dart.
final class NoticeTests: XCTestCase {
    private var fixture: [String: Any] = [:]
    private var me = ""
    private var alice = ""
    private var bob = ""
    private var secret: [UInt8] = []

    override func setUpWithError() throws {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "wraps", withExtension: "json", subdirectory: "Fixtures"))
        fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let keys = fixture["me"] as! [String: String]
        me = keys["pubkey"]!
        secret = bytes(keys["secret"]!)
        alice = fixture["alice"] as! String
        bob = fixture["bob"] as! String
    }

    private func push(_ name: String) -> [AnyHashable: Any] {
        let wraps = fixture["wraps"] as! [String: Any]
        return [
            "aps": ["alert": ["loc-key": "NOSTR_EVENT"], "mutable-content": 1],
            "event": wraps[name]!,
        ]
    }

    private func book(_ change: (inout Book.Identity) -> Void = { _ in }) -> Book {
        var identity = Book.Identity()
        identity.known = [alice]
        identity.names = [alice: "Alice", bob: "Bob"]
        change(&identity)
        var book = Book()
        book.identities = [me: identity]
        return book
    }

    private func notice(_ name: String, in book: Book, hasKey: Bool = true) -> Notice {
        Notice.of(push: Push(push(name), keys: { nil }), in: book, secret: { $0 == self.me && hasKey ? self.secret : nil }, now: 1_800_000_000)
    }

    private func shown(_ notice: Notice) throws -> Notice.Shown {
        guard case .shown(let shown) = notice else {
            XCTFail("hidden")
            throw XCTSkip()
        }
        return shown
    }

    func testOpensWhatDostrWraps() throws {
        let wraps = fixture["wraps"] as! [String: Any]
        let json = try JSONSerialization.data(withJSONObject: wraps["text"]!)
        let wrap = try JSONDecoder().decode(NostrEvent.self, from: json)
        let rumor = try GiftWrap.open(wrap, recipient: me, secret: secret)
        XCTAssertEqual(rumor.pubkey, alice)
        XCTAssertEqual(rumor.kind, 14)
        XCTAssertEqual(rumor.content, "Hello **there**, see [this](https://example.com)")

        XCTAssertThrowsError(try GiftWrap.open(wrap, recipient: alice, secret: secret))
        XCTAssertThrowsError(try GiftWrap.open(wrap, recipient: me, secret: bytes(String(repeating: "2", count: 64))))
    }

    func testSaysWhoWroteAndWhat() throws {
        let shown = try shown(notice("text", in: book()))
        XCTAssertEqual(shown.title, "Alice")
        XCTAssertEqual(shown.body, "Hello there, see this")
        XCTAssertNil(shown.subtitle)
        XCTAssertEqual(shown.conversation, fixture["conversationWithAlice"] as? String)
        XCTAssertEqual(shown.thread, "\(me):\(fixture["conversationWithAlice"] as! String)")
        XCTAssertEqual(shown.pubkey, me)
    }

    func testNamesTheIdentityWhenTheDeviceHasSeveral() throws {
        let shown = try shown(notice("text", in: book { $0.name = "Work" }))
        XCTAssertEqual(shown.subtitle, "Work")
    }

    func testAnUnknownNameIsAnNpub() throws {
        let shown = try shown(notice("text", in: book { $0.names = [:] }))
        XCTAssertTrue(shown.title.hasPrefix("npub1"), shown.title)
        XCTAssertTrue(shown.title.contains("..."))
        XCTAssertEqual(shown.title.count, 17)
    }

    func testWhatStrangersWriteIsNeitherNamedNorQuoted() throws {
        let shown = try shown(notice("text", in: book { $0.known = [] }))
        XCTAssertEqual(shown.title, "Message requests")
        XCTAssertEqual(shown.body, "New message")
        XCTAssertEqual(shown.thread, "\(me):requests")
        XCTAssertNil(shown.conversation)

        let accepted = try self.shown(notice("text", in: book {
            $0.known = []
            $0.accepted = [self.fixture["conversationWithAlice"] as! String]
        }))
        XCTAssertEqual(accepted.title, "Alice")
    }

    func testAGroupTakesItsName() throws {
        let shown = try shown(notice("group", in: book()))
        XCTAssertEqual(shown.title, "Trip to Rome")
        XCTAssertEqual(shown.body, "Alice: Group named \"Trip to Rome\"")
        XCTAssertEqual(shown.conversation, fixture["group"] as? String)
    }

    func testAFileSaysWhatItIs() throws {
        var book = book()
        book.strings.image = "Image"
        XCTAssertEqual(try shown(notice("file", in: book)).body, "Image")
    }

    func testHidesWhatIoliteWouldNotShow() {
        XCTAssertEqual(notice("reaction", in: book()), .hidden)
        XCTAssertEqual(notice("text", in: book { $0.blocked = [self.alice] }), .hidden)
        let conversation = fixture["conversationWithAlice"] as! String
        XCTAssertEqual(notice("text", in: book { $0.muted = [conversation: 0] }), .hidden)
        XCTAssertNotEqual(notice("text", in: book { $0.muted = [conversation: 1_700_000_000] }), .hidden)
        XCTAssertEqual(notice("text", in: Book()), .hidden, "an identity that left")
    }

    func testOnlySaysThatAMessageCameWithoutTheKey() throws {
        let shown = try shown(notice("text", in: book(), hasKey: false))
        XCTAssertEqual(shown.title, "New message")
        XCTAssertEqual(shown.body, "")
        XCTAssertEqual(shown.thread, "\(me):unopened")

        let sync = Notice.of(push: Push(["sync": true], keys: { nil }), in: book(), secret: { _ in nil }, now: 0)
        XCTAssertEqual(try self.shown(sync).pubkey, me)
    }

    func testReadsTheWordsOfTheApp() throws {
        let json = #"{"strings": {"newMessage": "Nouveau message"}, "identities": {"abc": {"known": ["def"], "muted": {"x": 0}}}}"#
        let book = try JSONDecoder().decode(Book.self, from: Data(json.utf8))
        XCTAssertEqual(book.strings.newMessage, "Nouveau message")
        XCTAssertEqual(book.strings.messageRequests, "Message requests")
        XCTAssertEqual(book.identities["abc"]?.known, ["def"])
        XCTAssertEqual(book.identities["abc"]?.muted, ["x": 0])
        XCTAssertEqual(Book.read(from: URL(fileURLWithPath: "/nowhere")).identities.count, 0)
    }

    func testAMentionGoesByItsNameInTheBody() throws {
        let npub = try XCTUnwrap(Bech32.encode(hrp: "npub", bytes(bob)))
        let rumor = NostrEvent(
            id: "", pubkey: alice, createdAt: 0, kind: 14, tags: [["p", me]], content: "ask nostr:\(npub)", sig: "")
        XCTAssertEqual(try shown(Notice.of(rumor, to: me, in: book(), now: 0)).body, "ask Bob")
    }

    func testEncodesAnNpub() {
        XCTAssertEqual(
            Bech32.encode(
                hrp: "npub", bytes("3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d")),
            "npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6")
    }

    func testReadsMarkdownAsText() {
        XCTAssertEqual(Markdown.plainText("**bold** and _italic_ and `code`"), "bold and italic and code")
        XCTAssertEqual(Markdown.plainText("- one\n- two"), "• one\n• two")
        XCTAssertEqual(Markdown.plainText("```\nlet a = 1\n```"), "let a = 1")
        XCTAssertEqual(Markdown.plainText("snake_case_name"), "snake_case_name")
        XCTAssertEqual(Markdown.plainText("2 * 3 * 4"), "2 * 3 * 4")
    }
}
