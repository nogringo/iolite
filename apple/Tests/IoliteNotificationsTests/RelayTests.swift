import Foundation
import XCTest

@testable import IoliteNotifications

/// Answers as a relay would, one message at a time.
private final class FakeSocket: RelaySocket, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [String]
    private let answer: ([Any]) -> [String]
    private(set) var sent = [[Any]]()
    private(set) var isClosed = false

    init(greets: [String] = [], answer: @escaping ([Any]) -> [String]) {
        waiting = greets
        self.answer = answer
    }

    func send(_ text: String) async throws {
        let message = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [Any]
        lock.withLock {
            sent.append(message)
            waiting += answer(message)
        }
    }

    func receive() async throws -> String {
        try lock.withLock {
            guard !waiting.isEmpty else { throw URLError(.networkConnectionLost) }
            return waiting.removeFirst()
        }
    }

    func close() { isClosed = true }
}

final class RelayTests: XCTestCase {
    private let secret = bytes(String(repeating: "1", count: 64))
    private let event =
        #"{"id":"a","pubkey":"b","created_at":1,"kind":21059,"tags":[["p","c"]],"content":"","sig":"d"}"#

    private func ask(_ socket: FakeSocket) async throws -> [NostrEvent] {
        try await Relay.events(
            at: "wss://relay.example", matching: ["kinds": [21059]], as: secret, now: 1_800_000_000,
            through: socket)
    }

    func testGivesWhatTheRelayKeeps() async throws {
        let event = event
        let socket = FakeSocket { _ in
            [#"["NOTICE","hello"]"#, #"["EVENT","other",\#(event)]"#, #"["EVENT","calls",\#(event)]"#, #"["EOSE","calls"]"#]
        }
        let events = try await ask(socket)
        XCTAssertEqual(events.map(\.id), ["a"])
        XCTAssertEqual(socket.sent.count, 1)
        XCTAssertTrue(socket.isClosed)
    }

    func testLogsInWhenTheRelayAsks() async throws {
        let event = event
        for greets in [true, false] {
            var isIn = false
            let socket = FakeSocket(greets: greets ? [#"["AUTH","word"]"#] : []) { message in
                switch message[0] as? String {
                case "REQ" where isIn:
                    return [#"["EVENT","calls",\#(event)]"#, #"["EOSE","calls"]"#]
                case "REQ":
                    let refusal = #"["CLOSED","calls","auth-required: who asks?"]"#
                    return greets ? [refusal] : [refusal, #"["AUTH","word"]"#]
                default:
                    isIn = true
                    let login = message[1] as! [String: Any]
                    return [#"["OK","\#(login["id"]!)",true,""]"#]
                }
            }
            let events = try await ask(socket)
            XCTAssertEqual(events.count, 1)
            XCTAssertEqual(socket.sent.map { $0[0] as? String }, ["REQ", "AUTH", "REQ"])

            let login = try NostrEvent.from(object: socket.sent[1][1])
            XCTAssertEqual(login.kind, 22242)
            XCTAssertEqual(login.tags, [["relay", "wss://relay.example"], ["challenge", "word"]])
            XCTAssertTrue(login.isSigned)
        }
    }

    func testDoesNotLogInUnasked() async throws {
        let socket = FakeSocket(greets: [#"["AUTH","word"]"#]) { _ in [#"["EOSE","calls"]"#] }
        _ = try await ask(socket)
        XCTAssertEqual(socket.sent.count, 1, "the relay does not learn who asks")
    }

    func testGivesUpWhenRefused() async {
        for refusal in [#"["CLOSED","calls","restricted: not here"]"#, "nonsense"] {
            let socket = FakeSocket { _ in [refusal] }
            do {
                _ = try await ask(socket)
                XCTFail("answered")
            } catch {}
            XCTAssertTrue(socket.isClosed)
        }
    }
}
