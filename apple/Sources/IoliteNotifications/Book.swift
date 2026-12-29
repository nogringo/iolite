import Foundation

/// What iolite writes for its notification service extension to word what a
/// push brings: lib/src/push/apple_push.dart writes it.
public struct Book: Decodable, Sendable {
    public struct Strings: Decodable, Sendable {
        var newMessage = "New message"
        var messageRequests = "Message requests"
        var image = "Image"
        var video = "Video"
        var audio = "Audio"
        var file = "File"
        /// With `{name}` where the name of the group goes.
        var groupNamed = "Group named \"{name}\""
        var groupNameRemoved = "Group name removed"
        var voiceCall = "Voice call"
        var videoCall = "Video call"
        var cashuToken = "Cashu token"
        var lightningInvoice = "Lightning invoice"
        var publicNote = "Public note"
        var article = "Article"
        var post = "Post"

        init() {}

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let defaults = Strings()
            func text(_ key: CodingKeys, _ fallback: String) -> String {
                (try? values.decodeIfPresent(String.self, forKey: key)) ?? fallback
            }
            newMessage = text(.newMessage, defaults.newMessage)
            messageRequests = text(.messageRequests, defaults.messageRequests)
            image = text(.image, defaults.image)
            video = text(.video, defaults.video)
            audio = text(.audio, defaults.audio)
            file = text(.file, defaults.file)
            groupNamed = text(.groupNamed, defaults.groupNamed)
            groupNameRemoved = text(.groupNameRemoved, defaults.groupNameRemoved)
            voiceCall = text(.voiceCall, defaults.voiceCall)
            videoCall = text(.videoCall, defaults.videoCall)
            cashuToken = text(.cashuToken, defaults.cashuToken)
            lightningInvoice = text(.lightningInvoice, defaults.lightningInvoice)
            publicNote = text(.publicNote, defaults.publicNote)
            article = text(.article, defaults.article)
            post = text(.post, defaults.post)
        }

        enum CodingKeys: String, CodingKey {
            case newMessage, messageRequests, image, video, audio, file, groupNamed, groupNameRemoved
            case voiceCall, videoCall, cashuToken, lightningInvoice, publicNote, article, post
        }
    }

    /// What the extension needs to know of one identity of the device.
    public struct Identity: Decodable, Sendable {
        /// Null when the device keeps one identity.
        var name: String?
        /// Those whose messages are not requests: the contacts and who the
        /// identity follows.
        var known: Set<String> = []
        /// The conversations that are not requests, whoever writes there.
        var accepted: Set<String> = []
        var names: [String: String] = [:]
        var subjects: [String: String] = [:]
        /// When each muted conversation rings again, in seconds, 0 for never.
        var muted: [String: Int] = [:]
        var blocked: Set<String> = []
        /// Where it receives messages and calls.
        var relays: [String] = []

        init() {}

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decodeIfPresent(String.self, forKey: .name)
            known = try values.decodeIfPresent(Set<String>.self, forKey: .known) ?? []
            accepted = try values.decodeIfPresent(Set<String>.self, forKey: .accepted) ?? []
            names = try values.decodeIfPresent([String: String].self, forKey: .names) ?? [:]
            subjects = try values.decodeIfPresent([String: String].self, forKey: .subjects) ?? [:]
            muted = try values.decodeIfPresent([String: Int].self, forKey: .muted) ?? [:]
            blocked = try values.decodeIfPresent(Set<String>.self, forKey: .blocked) ?? []
            relays = try values.decodeIfPresent([String].self, forKey: .relays) ?? []
        }

        func isMuted(_ conversation: String, now: Int) -> Bool {
            guard let until = muted[conversation] else { return false }
            return until == 0 || until > now
        }

        func name(of pubkey: String) -> String { names[pubkey] ?? Notice.shortNpub(pubkey) }

        enum CodingKeys: String, CodingKey {
            case name, known, accepted, names, subjects, muted, blocked, relays
        }
    }

    var strings = Strings()
    var identities: [String: Identity] = [:]

    init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        strings = try values.decodeIfPresent(Strings.self, forKey: .strings) ?? Strings()
        identities = try values.decodeIfPresent([String: Identity].self, forKey: .identities) ?? [:]
    }

    enum CodingKeys: String, CodingKey {
        case strings, identities
    }

    /// An empty book when there is none: the extension still says that a
    /// message came.
    public static func read(from url: URL?) -> Book {
        guard let url, let data = try? Data(contentsOf: url),
            let book = try? JSONDecoder().decode(Book.self, from: data)
        else { return Book() }
        return book
    }
}
