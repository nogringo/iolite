import Foundation
import IoliteShared
import UserNotifications

extension Notice {
    /// What a push of nostr-push-server brings, as the app would word it.
    /// [secret] gives the key of an identity, null when it is not on the device.
    static func of(
        push userInfo: [AnyHashable: Any], in book: Book, secret: (String) -> [UInt8]?, now: Int
    ) -> Notice {
        guard let event = userInfo["event"],
            JSONSerialization.isValidJSONObject(event),
            let json = try? JSONSerialization.data(withJSONObject: event),
            let wrap = try? JSONDecoder().decode(NostrEvent.self, from: json)
        else {
            // a sync, or an event too large to come along: only the app reads its relays
            let only = book.identities.count == 1 ? book.identities.keys.first : nil
            return unopened(for: only, in: book)
        }
        guard let recipient = wrap.values(of: "p").first, book.identities[recipient] != nil else {
            return .hidden
        }
        guard let secret = secret(recipient) else { return unopened(for: recipient, in: book) }
        guard let rumor = try? GiftWrap.open(wrap, recipient: recipient, secret: secret) else {
            return .hidden
        }
        return of(rumor, to: recipient, in: book, now: now)
    }
}

/// The notification service extension of iolite: it opens the gift wrap a
/// push brings and says who wrote and what, as iolite does on Android. What it
/// cannot open keeps the text the push came with, that a message came.
open class NotificationService: UNNotificationServiceExtension {
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent?

    override open func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        self.contentHandler = contentHandler
        original = request.content
        let notice = Notice.of(
            push: request.content.userInfo,
            in: Book.read(from: SharedPlaces.bookURL),
            secret: { IdentityKeys.secret(of: $0).map { [UInt8]($0) } },
            now: Int(Date().timeIntervalSince1970))
        finish(with: Self.content(of: notice, from: request.content))
    }

    override open func serviceExtensionTimeWillExpire() {
        if let original { finish(with: original) }
    }

    private func finish(with content: UNNotificationContent) {
        contentHandler?(content)
        contentHandler = nil
    }

    static func content(of notice: Notice, from original: UNNotificationContent) -> UNNotificationContent {
        guard case .shown(let shown) = notice else {
            // all three empty: iOS then shows nothing, given the filtering entitlement
            return UNMutableNotificationContent()
        }
        let content = (original.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        content.title = shown.title
        content.subtitle = shown.subtitle ?? ""
        content.body = shown.body
        content.threadIdentifier = shown.thread
        var userInfo = content.userInfo
        userInfo["pubkey"] = shown.pubkey
        userInfo["conversation"] = shown.conversation
        content.userInfo = userInfo
        return content
    }
}
