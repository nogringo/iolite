import 'dart:async';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip59/dostr_nip59.dart';

import '../calls/call_signals.dart';
import '../chat/chat_service.dart';
import 'message_notifications.dart';
import 'push_payload.dart';

/// Turns what the pushes bring into messages, and notifications of them.
class PushDelivery {
  /// Runs an action with the chat of an identity. False when there is none.
  final Future<bool> Function(
    String pubkey,
    Future<void> Function(ChatService chat) action,
  )
  withChat;
  final MessageNotifications notifications;
  final EventVerifier verifier;
  final RelayReqs reqs;

  /// Takes what sets up a call.
  final Future<void> Function(ChatService chat, Nip01Event wrap) onCall;

  /// Whether the user has the messages of an identity before their eyes.
  final bool Function(String pubkey) isShown;

  /// How long a signer or a relay may take: Android gives a push a few seconds.
  final Duration patience;

  final _waiting = <String, List<PushPayload>>{};
  final _delivering = <String>{};

  /// The messages the user was told of: each relay sends its own push.
  final _told = <String>{};

  PushDelivery({
    required this.withChat,
    required this.notifications,
    required this.verifier,
    required this.reqs,
    required this.onCall,
    required this.isShown,
    this.patience = const Duration(seconds: 10),
  });

  Future<void> receive(String pubkey, PushPayload payload) async {
    (_waiting[pubkey] ??= []).add(payload);
    if (!_delivering.add(pubkey)) return;
    try {
      while (_waiting.containsKey(pubkey)) {
        if (await withChat(pubkey, _deliver)) continue;
        _waiting.remove(pubkey);
        if (!isShown(pubkey)) await notifications.showUnopened(pubkey);
      }
    } finally {
      _delivering.remove(pubkey);
    }
  }

  /// Takes all that waits at once: a burst rings once for each conversation.
  Future<void> _deliver(ChatService chat) async {
    final toShow = <String>{};
    var isUnopened = false;
    var isStale = false;
    while (_waiting.containsKey(chat.me)) {
      for (final payload in _waiting.remove(chat.me)!) {
        final events = await _eventsOf(payload, chat);
        if (events == null) isUnopened = true;
        for (final event in events ?? const <Nip01Event>[]) {
          if (event.kind == kCallWrapKind) {
            await onCall(chat, event).timeout(patience, onTimeout: () {});
            continue;
          }
          final ReceivedMessage? received;
          try {
            received = await chat.receive(event).timeout(patience);
          } on TimeoutException {
            isUnopened = true;
            break;
          }
          if (received == null) {
            isUnopened |= chat.isUnopened(event.id);
            isStale = true;
            continue;
          }
          final (:message, :isNew) = received;
          final isUntold = _told.add(message.id);
          // a sync also brings back what the user left unread
          if (!isNew && (payload is PushedSync || !isUntold)) continue;
          if (message.sender == chat.me || chat.isBlocked(message.sender)) {
            continue;
          }
          toShow.add(message.conversationId);
        }
      }
    }
    if (isShown(chat.me)) return;
    for (final id in toShow) {
      final conversation = chat.conversationById(id);
      if (conversation == null) continue;
      await notifications.show(chat, conversation, alerts: true);
    }
    if (isStale) await notifications.refresh(chat);
    if (isUnopened) {
      await notifications.showUnopened(chat.me);
    } else {
      await notifications.settle();
    }
  }

  /// The gift wraps [payload] brings, null when a relay did not give them.
  Future<List<Nip01Event>?> _eventsOf(
    PushPayload payload,
    ChatService chat,
  ) async {
    final wraps = Filter(
      kinds: [GiftWrap.kGiftWrapEventKind, kCallWrapKind],
      pTags: [chat.me],
    );
    switch (payload) {
      case PushedCallback():
        return const [];
      case PushedEvent(:final event):
        return wraps.matches(event) && await verifier.verify(event)
            ? [event]
            : const [];
      case PushedId(:final id, :final relay, :final kind):
        // the push server does not choose where the identity logs in
        if (!chat.identityRelays.contains(relay)) return const [];
        final events = await _ask(chat, [relay], wraps..ids = [id]);
        if (events != null && events.isNotEmpty) return events;
        // the relay forgets a call after a while, and it is over
        return kind == kCallWrapKind ? const [] : null;
      case PushedSync():
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        // NIP-59 dates a wrap up to two days before it is sent
        wraps.since = now - const Duration(days: 2, hours: 1).inSeconds;
        return _ask(chat, chat.identityRelays, wraps);
    }
  }

  /// Null when no relay answered.
  Future<List<Nip01Event>?> _ask(
    ChatService chat,
    List<RelayUrl> relays,
    Filter filter,
  ) async {
    final req = reqs.req(
      relays: {
        for (final relay in relays) relay: [filter],
      },
      auth: AuthPolicy.allow(chat.identity),
      timeout: patience,
    );
    final events = {
      await for (final received in req.events)
        received.event.id: received.event,
    };
    final outcomes = await req.done;
    final isAnswered = outcomes.values.any(
      (outcome) => outcome.status == RelayRequestStatus.eose,
    );
    return events.isEmpty && !isAnswered ? null : events.values.toList();
  }
}
