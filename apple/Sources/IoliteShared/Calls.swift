import CryptoKit
import Foundation

/// Which call it is, as `CallNote` in lib/src/calls/system_calls.dart.
public struct CallNote: Equatable, Sendable {
    public let id: String
    public let me: String
    public let peer: String
    public let isVideo: Bool

    public init(id: String, me: String, peer: String, isVideo: Bool) {
        self.id = id
        self.me = me
        self.peer = peer
        self.isVideo = isVideo
    }

    public init?(json: String) {
        guard let values = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any],
            values.count == 4, let id = values[0] as? String, let me = values[1] as? String,
            let peer = values[2] as? String, let isVideo = values[3] as? Bool
        else { return nil }
        self.init(id: id, me: me, peer: peer, isVideo: isVideo)
    }

    public var json: String {
        let values: [Any] = [id, me, peer, isVideo]
        return (try? JSONSerialization.data(withJSONObject: values))
            .map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    /// How CallKit names it. NIP-AC wants a UUID for the id, and nothing holds
    /// the other to it.
    public var uuid: UUID {
        if let uuid = UUID(uuidString: id) { return uuid }
        let bytes = Array(SHA256.hash(data: Data(id.utf8)).prefix(16))
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}

/// A call that rings, as the extension hands it to the app.
public struct RingingCall: Equatable, Sendable {
    public let note: CallNote
    public let name: String
    /// The identity it is for, when the device has several.
    public let identity: String?
    /// The gift wrap of the offer, in JSON. Null when it did not come along:
    /// the relay still has it.
    public var wrap: String?

    public init(note: CallNote, name: String, identity: String?, wrap: String?) {
        self.note = note
        self.name = name
        self.identity = identity
        self.wrap = wrap
    }

    public init?(payload: [AnyHashable: Any]) {
        guard let json = payload["note"] as? String, let note = CallNote(json: json),
            let name = payload["name"] as? String
        else { return nil }
        self.init(
            note: note, name: name, identity: payload["identity"] as? String,
            wrap: payload["wrap"] as? String)
    }

    public var payload: [String: String] {
        var payload = ["note": note.json, "name": name]
        payload["identity"] = identity
        payload["wrap"] = wrap
        return payload
    }
}

/// The calls that already rang here. Each relay sends its own push for a call,
/// and the app may have heard of it by itself.
public enum RungCalls {
    private static let key = "rungCalls"
    private static let most = 20

    public static func contains(_ id: String, in defaults: UserDefaults? = shared) -> Bool {
        defaults?.stringArray(forKey: key)?.contains(id) ?? false
    }

    public static func add(_ id: String, in defaults: UserDefaults? = shared) {
        guard let defaults, !contains(id, in: defaults) else { return }
        defaults.set(Array(((defaults.stringArray(forKey: key) ?? []) + [id]).suffix(most)), forKey: key)
    }

    public static var shared: UserDefaults? {
        SharedPlaces.appGroup.flatMap { UserDefaults(suiteName: $0) }
    }
}
