import Foundation
import IoliteShared
import UserNotifications
#if os(iOS)
    import CallKit
#endif

extension Notice {
    /// What a push of nostr-push-server brings, as the app would word it.
    /// [secret] gives the key of an identity, null when it is not on the device.
    static func of(
        push: Push, in book: Book, secret: (String) -> [UInt8]?, now: Int
    ) -> Notice {
        guard case .event(let wrap) = push else {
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
/// push brings and says who wrote and what, as iolite does on Android, or has
/// CallKit ring for a call. What it cannot open keeps the text the push came
/// with, that a message came.
open class NotificationService: UNNotificationServiceExtension {
    private var answer: Answer?
    /// What iOS shows when the time is up.
    private var fallback: UNNotificationContent?
    private var search: Task<Void, Never>?

    override open func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let answer = Answer(contentHandler)
        self.answer = answer
        nonisolated(unsafe) let content = request.content
        let push = Push(content.userInfo, keys: Self.pushKeys)
        let book = Book.read(from: SharedPlaces.bookURL)
        let now = Int(Date().timeIntervalSince1970)
        guard push.isOfCall else {
            fallback = content
            let notice = Notice.of(push: push, in: book, secret: Self.secret, now: now)
            return answer.give(Self.content(of: notice, from: content))
        }
        fallback = Self.content(of: .hidden, from: content)
        search = Task {
            let call = await IncomingCall(book: book, secret: Self.secret, now: now, wraps: Self.wraps)
                .ringing(for: push)
            let notice = await Self.ring(for: call, in: book)
            answer.give(Self.content(of: notice, from: content))
        }
    }

    override open func serviceExtensionTimeWillExpire() {
        search?.cancel()
        if let fallback { answer?.give(fallback) }
    }

    /// What iOS waits for, once.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: ((UNNotificationContent) -> Void)?

        init(_ handler: @escaping (UNNotificationContent) -> Void) { self.handler = handler }

        func give(_ content: UNNotificationContent) {
            lock.lock()
            let handler = self.handler
            self.handler = nil
            lock.unlock()
            handler?(content)
        }
    }

    @Sendable private static func secret(of pubkey: String) -> [UInt8]? {
        IdentityKeys.secret(of: pubkey).map { [UInt8]($0) }
    }

    private static func pushKeys() -> PushKeys? {
        do {
            return try PushKeys.saved()
        } catch {
            NSLog("The keys of the pushes could not be read: \(error)")
            return nil
        }
    }

    /// The system gives the extension half a minute for all it does.
    private static let patience: UInt64 = 12_000_000_000

    @Sendable private static func wraps(
        at relay: String, for pubkey: String, secret: [UInt8]
    ) async -> [NostrEvent] {
        guard let url = URL(string: relay) else { return [] }
        let now = Int(Date().timeIntervalSince1970)
        let socket = WebSocket(to: url)
        let deadline = Task {
            try await Task.sleep(nanoseconds: patience)
            socket.close()
        }
        defer { deadline.cancel() }
        let filter: [String: Any] = [
            // an iolite-server keeps them for a minute
            "kinds": [CallSignal.wrapKind], "#p": [pubkey], "since": now - 60,
        ]
        do {
            return try await Relay.events(at: relay, matching: filter, as: secret, now: now, through: socket)
        } catch {
            NSLog("The relay did not give a call: \(error)")
            return []
        }
    }

    /// Has the app take [call]: iOS starts it, and rings.
    private static func ring(for call: RingingCall?, in book: Book) async -> Notice {
        guard let call, !RungCalls.contains(call.note.id) else { return .hidden }
        RungCalls.add(call.note.id)
        #if os(iOS)
            var bare = call
            bare.wrap = nil
            for call in [call, bare] {
                do {
                    try await CXProvider.reportNewIncomingVoIPPushPayload(call.payload)
                    return .hidden
                } catch {
                    NSLog("CallKit did not take a call: \(error)")
                }
            }
        #endif
        return Notice.of(call, in: book)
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
