import Foundation

/// What a message says where no card shows, roughly as `wordsOf` in
/// lib/src/ui/message_cards.dart does it. Tokens and invoices go without their
/// amount, which the app words in its language.
enum Words {
    static func of(_ text: String, _ strings: Book.Strings, nameOf: (String) -> String) -> String {
        var words = replacing(token, in: text) { $0.count < shortestToken ? nil : strings.cashuToken }
        words = replacing(invoice, in: words) { isInvoice($0) ? strings.lightningInvoice : nil }
        words = replacing(post, in: words) { Nip19.post($0).map { strings[keyPath: $0] } }
        words = replacing(media, in: words) {
            videoEndings.contains($0.lowercased()) ? strings.video : strings.image
        }
        // last, as a name keeps what looks like a mark
        return replacing(person, in: Markdown.plainText(words)) { Nip19.pubkey($0).map(nameOf) }
    }

    /// No token is this short, but a word can start like one.
    private static let shortestToken = 60

    // no \w here: it takes in the letters of every script, and Japanese puts
    // no space before an address
    private static let token = card(#"(?:cashu:(?://)?)?(cashu(?:Ae|B[opv])[A-Za-z0-9_+/-]+=*)"#)
    private static let invoice = card(
        "(?:lightning:(?://)?)?(lnbc[a-z0-9]+)", options: .caseInsensitive)
    private static let post = card(
        "(?:nostr:)?((?:note|nevent|naddr)1[02-9ac-hj-np-z]+)",
        alone: "(?:nostr:|(?<!:))((?:note|nevent|naddr)1[02-9ac-hj-np-z]+)")
    private static let person = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9/=?&#%.+-])(?:nostr:|(?<!:))(n(?:pub|profile)1[02-9ac-hj-np-z]+)"#
            + #"(?![A-Za-z0-9@]|\.[A-Za-z0-9_])"#)

    private static let imageEndings = [
        "jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "heif", "jxl", "svg", "bmp", "tif", "tiff",
    ]
    // not ts, which is TypeScript more often than a film
    private static let videoEndings = [
        "mp4", "m4v", "mov", "webm", "mkv", "avi", "ogv", "3gp", "mpg", "mpeg",
    ]
    /// The address of an image or of a video, by its extension. Not the one of
    /// a Markdown link, which goes with its marks.
    private static let media = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_`]|\]\()https?://[^\s<>"`\[\]/?#]+/[^\s<>"`\[\]?#]*\.("#
            + (imageEndings + videoEndings).joined(separator: "|")
            + #")(?![A-Za-z0-9_/%=&+@-]|\.[A-Za-z0-9])(?:[?#][^\s<>"`]*[^\s<>"`.,;:!?'*_)\]}])?"#,
        options: .caseInsensitive)

    /// The marks of code around [pattern] go with it, and one in a web address
    /// belongs to it.
    private static func card(
        _ pattern: String, alone: String? = nil, options: NSRegularExpression.Options = []
    ) -> NSRegularExpression {
        try! NSRegularExpression(
            pattern: #"(`{1,3})\s*"# + pattern + #"\s*\1|(?<![A-Za-z0-9_/=?&#%.+-])"# + (alone ?? pattern),
            options: options)
    }

    /// [text] with what [words] makes of the last group of each match in its
    /// place. The match stays when that is nil.
    private static func replacing(
        _ rule: NSRegularExpression, in text: String, with words: (String) -> String?
    ) -> String {
        let result = NSMutableString(string: text)
        let matches = rule.matches(in: text, range: NSRange(location: 0, length: result.length))
        for match in matches.reversed() {
            let groups = (1..<match.numberOfRanges).map(match.range(at:))
            guard let group = groups.last(where: { $0.location != NSNotFound }),
                let words = words(result.substring(with: group))
            else { continue }
            result.replaceCharacters(in: match.range, with: words)
        }
        return result as String
    }

    private static func isInvoice(_ text: String) -> Bool {
        guard let hrp = Bech32.decode(text)?.hrp else { return false }
        return hrp.range(of: "^lnbc([1-9][0-9]*[munp]?)?$", options: .regularExpression) != nil
    }
}

/// The addresses of people and of posts.
enum Nip19 {
    /// Whose npub or nprofile [address] is.
    static func pubkey(_ address: String) -> String? {
        guard let (hrp, bytes) = decode(address) else { return nil }
        switch hrp {
        case "npub": return bytes.count == 32 ? Hex.encode(bytes) : nil
        case "nprofile": return value(0, of: 32, in: bytes).map { Hex.encode($0) }
        default: return nil
        }
    }

    /// The words for the post at [address]. Nil for a private message, which
    /// nothing else can show.
    static func post(_ address: String) -> KeyPath<Book.Strings, String>? {
        guard let (hrp, bytes) = decode(address) else { return nil }
        if hrp == "note" { return bytes.count == 32 ? \.publicNote : nil }
        let kind = value(3, of: 4, in: bytes).map { $0.reduce(0) { $0 << 8 | Int($1) } }
        switch kind {
        case 1: return \.publicNote
        case 30023: return \.article
        case Notice.chatMessageKind, Notice.fileMessageKind: return nil
        case nil where hrp == "naddr": return nil
        default: return \.post
        }
    }

    private static func decode(_ address: String) -> (hrp: String, bytes: [UInt8])? {
        guard let (hrp, words) = Bech32.decode(address), let bytes = Bech32.bytes(of: words) else {
            return nil
        }
        return (hrp, bytes)
    }

    /// The first value of [type] that is [length] bytes long.
    private static func value(_ type: UInt8, of length: Int, in bytes: [UInt8]) -> ArraySlice<UInt8>? {
        var rest = bytes[...]
        while rest.count >= 2 {
            let found = rest.removeFirst()
            let count = Int(rest.removeFirst())
            guard rest.count >= count else { return nil }
            if found == type, count == length { return rest.prefix(count) }
            rest = rest.dropFirst(count)
        }
        return nil
    }
}
