import CryptoKit
import Foundation

/// What a notification says, as on Android (lib/src/push/message_notifications.dart).
public enum Notice: Equatable, Sendable {
    /// What iolite would not show. Only an extension with the filtering
    /// entitlement can keep iOS from showing it anyway.
    case hidden
    case shown(Shown)

    public struct Shown: Equatable, Sendable {
        public var title: String
        /// The identity it is for, when the device has several.
        public var subtitle: String?
        public var body: String
        /// Groups the notifications of a conversation, as the tags of Android.
        public var thread: String
        public var pubkey: String?
        public var conversation: String?
    }

    static let chatMessageKind = 14
    static let fileMessageKind = 15

    /// A message came that the extension cannot read: the key is in a bunker,
    /// or the push did not bring it.
    static func unopened(for pubkey: String?, in book: Book) -> Notice {
        .shown(Shown(
            title: book.strings.newMessage,
            subtitle: pubkey.flatMap { book.identities[$0]?.name },
            body: "",
            thread: "\(pubkey ?? ""):unopened",
            pubkey: pubkey,
            conversation: nil))
    }

    /// What [rumor], which came to [me], says.
    static func of(_ rumor: NostrEvent, to me: String, in book: Book, now: Int) -> Notice {
        guard let identity = book.identities[me] else { return .hidden }
        let strings = book.strings
        let sender = rumor.pubkey
        guard sender != me, !identity.blocked.contains(sender),
            rumor.kind == chatMessageKind || rumor.kind == fileMessageKind
        else { return .hidden }

        let participants = Set([sender] + rumor.values(of: "p"))
        let conversation = conversationId(of: participants)
        if let until = identity.muted[conversation], until == 0 || until > now { return .hidden }

        let isRequest = !identity.accepted.contains(conversation) && !identity.known.contains(sender)
        if isRequest {
            return .shown(Shown(
                title: strings.messageRequests,
                subtitle: identity.name,
                body: strings.newMessage,
                thread: "\(me):requests",
                pubkey: me,
                conversation: nil))
        }

        func name(_ pubkey: String) -> String { identity.names[pubkey] ?? shortNpub(pubkey) }
        let others = participants.subtracting([me]).sorted()
        let isGroup = others.count > 1
        let subject = rumor.values(of: "subject").first.map(cleanSubject)
        let text: String
        if rumor.kind == fileMessageKind {
            text = fileLabel(of: rumor, strings)
        } else if isGroup, let subject, rumor.content.isEmpty {
            text = subject.isEmpty
                ? strings.groupNameRemoved
                : strings.groupNamed.replacingOccurrences(of: "{name}", with: subject)
        } else {
            text = Markdown.plainText(rumor.content)
        }
        let title: String
        if isGroup {
            let named = subject.flatMap { $0.isEmpty ? nil : $0 } ?? identity.subjects[conversation]
            title = named ?? members(others.map(name))
        } else {
            title = name(sender)
        }
        return .shown(Shown(
            title: title,
            subtitle: identity.name,
            body: isGroup ? "\(name(sender)): \(text)" : text,
            thread: "\(me):\(conversation)",
            pubkey: me,
            conversation: conversation))
    }

    /// The sha256 of the sorted participants, the user's included, as
    /// `conversationIdOf` in lib/src/chat/models.dart.
    static func conversationId(of participants: Set<String>) -> String {
        let joined = participants.sorted().joined()
        return Hex.encode(SHA256.hash(data: Data(joined.utf8)))
    }

    static func members(_ names: [String]) -> String {
        let shown = names.prefix(3).joined(separator: ", ")
        return names.count > 3 ? "\(shown) +\(names.count - 3)" : shown
    }

    static func cleanSubject(_ subject: String) -> String {
        subject.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func fileLabel(of rumor: NostrEvent, _ strings: Book.Strings) -> String {
        let type = rumor.values(of: "file-type").first ?? ""
        if type.hasPrefix("image/") { return strings.image }
        if type.hasPrefix("video/") { return strings.video }
        if type.hasPrefix("audio/") { return strings.audio }
        return type == "application/pdf" ? "PDF" : strings.file
    }

    static func shortNpub(_ pubkey: String) -> String {
        guard let bytes = Hex.decode(pubkey), let npub = Bech32.encode(hrp: "npub", bytes) else {
            return pubkey
        }
        return "\(npub.prefix(10))...\(npub.suffix(4))"
    }
}
