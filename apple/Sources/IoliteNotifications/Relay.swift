import Foundation

/// The two ways of a connection to a relay.
protocol RelaySocket: Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close()
}

struct WebSocket: RelaySocket {
    let task: URLSessionWebSocketTask

    init(to url: URL) {
        task = URLSession.shared.webSocketTask(with: url)
        // a session description fits many times
        task.maximumMessageSize = 1 << 20
        task.resume()
    }

    func send(_ text: String) async throws { try await task.send(.string(text)) }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: return ""
        }
    }

    func close() { task.cancel(with: .normalClosure, reason: nil) }
}

enum RelayError: Error {
    case refused(String)
    case tooLate
}

/// Asks a relay for what it keeps for an identity, which logs in when the relay
/// wants to know who asks (NIP-42).
enum Relay {
    static func events(
        at relay: String, matching filter: [String: Any], as secret: [UInt8], now: Int,
        through socket: RelaySocket
    ) async throws -> [NostrEvent] {
        defer { socket.close() }
        let id = "calls"
        let request = try text(["REQ", id, filter])
        var events = [NostrEvent]()
        var challenge: String?
        var isRefused = false
        var login: String?

        func logIn() async throws {
            guard isRefused, login == nil, let challenge else { return }
            let event = try NostrEvent.signed(
                by: secret, createdAt: now, kind: 22242,
                tags: [["relay", relay], ["challenge", challenge]], content: "")
            login = event.id
            try await socket.send(try text(["AUTH", event.json]))
        }

        try await socket.send(request)
        while true {
            let received = try await socket.receive()
            guard let message = try? JSONSerialization.jsonObject(with: Data(received.utf8)) as? [Any],
                let type = message.first as? String
            else { continue }
            switch type {
            case "AUTH":
                challenge = message.dropFirst().first as? String
                try await logIn()
            case "CLOSED":
                guard message.dropFirst().first as? String == id else { continue }
                let reason = message.dropFirst(2).first as? String ?? ""
                guard login == nil, reason.hasPrefix("auth-required:") else {
                    throw RelayError.refused(reason)
                }
                isRefused = true
                try await logIn()
            case "OK":
                guard message.count > 2, message[1] as? String == login else { continue }
                guard message[2] as? Bool == true else {
                    throw RelayError.refused(message.dropFirst(3).first as? String ?? "")
                }
                try await socket.send(request)
            case "EVENT":
                guard message.count > 2, message[1] as? String == id,
                    let event = try? NostrEvent.from(object: message[2])
                else { continue }
                events.append(event)
            case "EOSE":
                if message.dropFirst().first as? String == id { return events }
            default:
                continue
            }
        }
    }

    private static func text(_ message: [Any]) throws -> String {
        String(
            decoding: try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes),
            as: UTF8.self)
    }

    /// Two spellings of one address give the same.
    static func normal(_ address: String) -> String? {
        guard var parts = URLComponents(string: address), let host = parts.host, let scheme = parts.scheme
        else { return nil }
        parts.scheme = scheme.lowercased()
        parts.host = host.lowercased()
        if parts.port == (parts.scheme == "ws" ? 80 : 443) { parts.port = nil }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.string
    }
}
