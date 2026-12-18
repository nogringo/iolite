import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'package:flutter/foundation.dart';

import '../config.dart';
import '../data_keys/data_key_list.dart';
import '../data_keys/data_signers.dart';
import 'chat_store.dart';
import 'models.dart';

/// NIP-17 messages of one identity, with everything the user writes for
/// themselves kept under the data keys of the `dm` scope.
class ChatService extends ChangeNotifier {
  final NostrSigner identity;
  final DataSigners dataSigners;
  final GiftWrap giftWrap;
  final RelayReqs reqs;
  final PublishQueue queue;
  final DmRelaysFetcher dmRelaysFetcher;
  final ChatStore store;

  DataKeyList list;
  List<RelayUrl> _identityRelays = [];

  final _conversations = <String, Conversation>{};
  final _messageIds = <String>{};
  final _expiring = <String, ChatMessage>{};
  final _knownWraps = <String>{};
  final _state = <String, StateEntry>{};
  final _dirtyState = <String>{};
  final _staleWraps = <String, Set<String>>{};
  StateEntry? _blockedEntry;
  Set<String> _blocked = const {};

  final _subscriptions = <StreamSubscription<RelayReqEvent>>[];
  Timer? _stateTimer;
  Timer? _deletionTimer;
  Timer? _expiryTimer;
  Timer? _notifyTimer;
  bool _disposed = false;

  ChatService({
    required this.identity,
    required this.dataSigners,
    required this.giftWrap,
    required this.reqs,
    required this.queue,
    required this.dmRelaysFetcher,
    required this.store,
    required this.list,
  });

  String get me => identity.publicKey;

  /// False once relays answered that the identity has no kind 10050.
  bool hasDmRelays = true;

  List<RelayUrl> get identityRelays => _identityRelays;

  List<RelayUrl> get dataRelays {
    final listed = list.relays.map(RelayUrl.tryParse).nonNulls.toList();
    return listed.isEmpty ? _identityRelays : listed;
  }

  /// The active `dm` keys this device can sign with.
  List<NostrSigner> get writableKeys => [
    for (final key in list.activeKeysOf(kDmScope))
      ?dataSigners.signerOf(key.pubkey),
  ];

  /// The `dm` keys of the list this device cannot reach.
  List<DataKey> get unreachableKeys => [
    for (final key in list.keysOf(kDmScope))
      if (!dataSigners.has(key.pubkey)) key,
  ];

  bool get canWrite => writableKeys.isNotEmpty;

  /// The conversations with something to show, the latest first. Those where
  /// everyone else is blocked are left out.
  List<Conversation> get conversations {
    final latest = <Conversation, int>{
      for (final conversation in _conversations.values)
        if (!everyoneBlocked(conversation))
          conversation: ?lastOf(conversation)?.createdAt,
    };
    return latest.keys.toList()
      ..sort((a, b) => latest[b]!.compareTo(latest[a]!));
  }

  Conversation conversationWith(Set<String> others) {
    final participants = {me, ...others};
    final id = conversationIdOf(participants);
    return _conversations.putIfAbsent(id, () => Conversation(id, participants));
  }

  Conversation? conversationById(String? id) => _conversations[id];

  int readAt(String conversationId) =>
      int.tryParse(_state[readMarkerOf(conversationId)]?.content ?? '') ?? 0;

  int unreadOf(Conversation conversation) {
    final since = readAt(conversation.id);
    return messagesOf(conversation)
        .where((m) => m.sender != me && m.createdAt > since)
        .length;
  }

  /// The accounts whose messages are hidden.
  Set<String> get blocked {
    final entry = _state[kBlockedState];
    if (!identical(entry, _blockedEntry)) {
      _blockedEntry = entry;
      _blocked = blockedOf(entry?.content);
    }
    return _blocked;
  }

  bool isBlocked(String pubkey) => blocked.contains(pubkey);

  bool everyoneBlocked(Conversation conversation) =>
      conversation.othersThan(me).every(isBlocked);

  /// The messages of [conversation] from accounts that are not blocked.
  List<ChatMessage> messagesOf(Conversation conversation) {
    final blocked = this.blocked;
    if (blocked.isEmpty) return conversation.messages;
    return [
      for (final message in conversation.messages)
        if (!blocked.contains(message.sender)) message,
    ];
  }

  ChatMessage? lastOf(Conversation conversation) {
    final blocked = this.blocked;
    return conversation.messages.reversed
        .where((message) => !blocked.contains(message.sender))
        .firstOrNull;
  }

  bool isGroup(Conversation conversation) =>
      conversation.othersThan(me).length > 1;

  /// NIP-17: the newest `subject` names the conversation. Only a group has a
  /// name: between two people, the other could pass for someone else.
  String? subjectOf(Conversation conversation) {
    if (!isGroup(conversation)) return null;
    final blocked = this.blocked;
    final subject = conversation.messages.reversed
        .where((message) => !blocked.contains(message.sender))
        .map((message) => message.subject)
        .nonNulls
        .firstOrNull;
    return subject == null || subject.isEmpty ? null : subject;
  }

  String draft(String conversationId) =>
      _state[draftOf(conversationId)]?.content ?? '';

  /// The seconds after which what the user sends to a conversation
  /// disappears, 0 when it stays.
  int disappearAfter(String conversationId) {
    final seconds = settingsIn(
      _state[settingsOf(conversationId)]?.content,
    )[kDisappearAfter];
    return seconds is int && seconds > 0 ? seconds : 0;
  }

  Future<void> start() async {
    _knownWraps.addAll(await store.knownWraps());
    _state.addAll(await store.state());
    final expirations = await store.expirations();
    final expired = <String>[];
    for (final rumor in await store.messages()) {
      final expiresAt = expirations[rumor.id];
      if (_isPast(expiresAt)) {
        expired.add(rumor.id);
      } else {
        _addMessage(ChatMessage.fromRumor(rumor, expiresAt: expiresAt));
      }
    }
    if (expired.isNotEmpty) await store.deleteMessages(expired);
    _scheduleExpiry();
    _changed();

    final lookup = await dmRelaysFetcher.lookup(me);
    if (_disposed) return;
    switch (lookup) {
      case EventFound(:final event):
        _identityRelays = dmRelaysOf(event);
        hasDmRelays = _identityRelays.isNotEmpty;
      case EventNotFound():
        hasDmRelays = false;
      case EventUnavailable():
        break;
    }
    _subscribe();
    _changed();
  }

  /// Publishes the identity's kind 10050, the relays where others send it
  /// messages. One identity signature.
  Future<void> publishDmRelays(List<String> urls) async {
    final event = await identity.sign(
      Nip01Event(
        pubkey: me,
        kind: 10050,
        tags: [
          for (final url in urls) ['relay', url],
        ],
        content: '',
      ),
    );
    await queue.publish(
      event,
      relaySet: UrlSet.fallback([UrlSet.outbox(me), UrlSet.explicit(urls)]),
      account: me,
    );
    _identityRelays = dmRelaysOf(event);
    hasDmRelays = _identityRelays.isNotEmpty;
    _subscribe();
    _changed();
  }

  void updateList(DataKeyList list) {
    this.list = list;
    _subscribe();
    _changed();
  }

  void _subscribe() {
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _subscriptions.clear();
    if (_disposed) return;

    if (_identityRelays.isNotEmpty) {
      _listen(
        relays: _identityRelays,
        recipient: me,
        auth: AuthPolicy.allow(identity),
        open: _openForIdentity,
      );
    }
    final relays = dataRelays;
    if (relays.isEmpty) return;
    for (final key in list.keysOf(kDmScope)) {
      final signer = dataSigners.signerOf(key.pubkey);
      if (signer == null) continue;
      _listen(
        relays: relays,
        recipient: key.pubkey,
        auth: AuthPolicy.allow(signer),
        open: (wrap) => _openForDataKey(wrap, signer),
      );
    }
  }

  void _listen({
    required List<RelayUrl> relays,
    required String recipient,
    required AuthPolicy auth,
    required Future<void> Function(Nip01Event wrap) open,
  }) {
    final req = reqs.req(
      relays: {
        for (final relay in relays)
          relay: [
            Filter(kinds: [GiftWrap.kGiftWrapEventKind], pTags: [recipient]),
          ],
      },
      closeOnEose: false,
      auth: auth,
    );
    _subscriptions.add(
      req.events.listen((received) async {
        final wrap = received.event;
        if (!_knownWraps.add(wrap.id)) return;
        // NIP-40: a relay may still serve what expired
        if (_isPast(expirationOf(wrap))) return store.markWrap(wrap.id);
        try {
          await open(wrap);
        } on SignerRequestException {
          // the signer may accept it next time
          _knownWraps.remove(wrap.id);
          return;
        } on GiftWrapDecryptionException {
          _knownWraps.remove(wrap.id);
          return;
        } on GiftWrapException {
          // malformed for good
        }
        await store.markWrap(wrap.id);
      }),
    );
  }

  /// A message someone sent to the identity. NIP-17: the rumor must have the
  /// pubkey that signed the seal.
  Future<void> _openForIdentity(Nip01Event wrap) async {
    final opened = await giftWrap.fromGiftWrap(
      giftWrap: wrap,
      customSigner: identity,
    );
    if (!opened.isPubkeyMatch) return;
    if (opened.rumor.kind != kChatMessageKind) return;
    await _keepMessage(opened.rumor, expiresAt: _expirationOf(opened));
  }

  /// Something the user wrote for themselves. The seal must be signed by one
  /// of their own `dm` keys, since anyone can send a wrap to a data pubkey.
  Future<void> _openForDataKey(Nip01Event wrap, NostrSigner signer) async {
    final opened = await giftWrap.fromGiftWrap(
      giftWrap: wrap,
      customSigner: signer,
    );
    if (!list.trustedPubkeysOf(kDmScope).contains(opened.sender)) return;
    final rumor = opened.rumor;
    switch (rumor.kind) {
      case kChatMessageKind when rumor.pubkey == me:
        await _keepMessage(rumor, expiresAt: _expirationOf(opened));
      case kAppStateKind when opened.isPubkeyMatch:
        final d = rumor.tags
            .where((tag) => tag.length > 1 && tag[0] == 'd')
            .map((tag) => tag[1])
            .firstOrNull;
        if (d != null) await _mergeState(d, rumor, wrap.id, signer.publicKey);
    }
  }

  /// NIP-17 puts the expiration on the wrap and on the seal: the earliest of
  /// the two.
  static int? _expirationOf(GiftWrapUnwrapResult opened) {
    final expirations = [
      ?expirationOf(opened.giftWrap),
      ?expirationOf(opened.seal),
    ];
    return expirations.isEmpty ? null : expirations.reduce(min);
  }

  static bool _isPast(int? expiresAt) =>
      expiresAt != null && expiresAt <= _now();

  Future<void> _keepMessage(Nip01Event rumor, {int? expiresAt}) async {
    if (_isPast(expiresAt)) return;
    final message = ChatMessage.fromRumor(rumor, expiresAt: expiresAt);
    if (!message.participants.contains(me)) return;
    if (!_addMessage(message)) return;
    await store.putMessage(rumor, expiresAt: expiresAt);
    _scheduleExpiry();
    _changed();
  }

  bool _addMessage(ChatMessage message) {
    if (!_messageIds.add(message.id)) return false;
    _conversations
        .putIfAbsent(
          message.conversationId,
          () => Conversation(message.conversationId, message.participants),
        )
        .add(message);
    if (message.expiresAt != null) _expiring[message.id] = message;
    return true;
  }

  void _scheduleExpiry() {
    _expiryTimer?.cancel();
    _expiryTimer = null;
    if (_expiring.isEmpty || _disposed) return;
    final next = _expiring.values.map((m) => m.expiresAt!).reduce(min);
    // a timer of the web overflows past 24 days and fires at once
    final wait = Duration(seconds: (next - _now()).clamp(0, 86400));
    _expiryTimer = Timer(wait, _dropExpired);
  }

  Future<void> _dropExpired() async {
    final expired = [
      for (final message in _expiring.values)
        if (_isPast(message.expiresAt)) message,
    ];
    for (final message in expired) {
      _expiring.remove(message.id);
      _messageIds.remove(message.id);
      _conversations[message.conversationId]?.messages.remove(message);
    }
    _scheduleExpiry();
    if (expired.isEmpty) return;
    _changed();
    await store.deleteMessages(expired.map((message) => message.id));
  }

  /// The latest `created_at` wins. Gift wraps are not replaceable, so the
  /// wraps of the versions that lost are deleted.
  Future<void> _mergeState(
    String d,
    Nip01Event rumor,
    String wrapId,
    String dataPubkey,
  ) async {
    final current = _state[d];
    if (current == null || rumor.createdAt > current.createdAt) {
      current?.wraps.forEach(_deleteLater);
      final entry = StateEntry(
        createdAt: rumor.createdAt,
        content: rumor.content,
        wraps: {dataPubkey: wrapId},
      );
      _state[d] = entry;
      _dirtyState.remove(d);
      await store.putState(d, entry);
      _changed();
    } else if (rumor.createdAt == current.createdAt &&
        !current.wraps.containsKey(dataPubkey)) {
      current.wraps[dataPubkey] = wrapId;
      await store.putState(d, current);
    } else if (current.wraps[dataPubkey] != wrapId) {
      _deleteLater(dataPubkey, wrapId);
    }
  }

  /// Names [conversation] for every member, or takes its name away when
  /// [subject] is empty. NIP-17 carries the name in a message.
  Future<void> setSubject(Conversation conversation, String subject) async {
    final cleaned = cleanSubject(subject);
    if (cleaned == (subjectOf(conversation) ?? '')) return;
    await send(conversation.othersThan(me), '', subject: cleaned);
  }

  /// Sends [content] to [others]. The identity seals one copy per recipient,
  /// and each data key seals the user's own copy. With a timer on the
  /// conversation every copy expires, unless the message only names a group:
  /// its name would go with it.
  Future<void> send(
    Set<String> others,
    String content, {
    String? subject,
  }) async {
    final keys = writableKeys;
    if (keys.isEmpty) {
      throw StateError('No data key of the dm scope is reachable here');
    }
    final recipients = others.difference({me});
    final rumor = Nip01Event(
      pubkey: me,
      kind: kChatMessageKind,
      tags: [
        for (final pubkey in recipients.isEmpty ? {me} : recipients)
          ['p', pubkey],
        if (subject != null) ['subject', subject],
      ],
      content: content,
    );
    final timer = subject != null && content.isEmpty
        ? 0
        : disappearAfter(conversationIdOf({me, ...others}));
    final expiresAt = timer > 0 ? rumor.createdAt + timer : null;

    final wraps = <(Nip01Event, UrlSet)>[
      for (final recipient in recipients)
        (
          await _wrap(rumor, recipient, identity, expiresAt),
          UrlSet.dm(recipient),
        ),
      ...await _wrapForDataKeys(rumor, keys, expiresAt),
    ];
    for (final (wrap, relaySet) in wraps) {
      _knownWraps.add(wrap.id);
      await store.markWrap(wrap.id);
      await queue.publish(wrap, relaySet: relaySet, account: me);
    }
    await _keepMessage(rumor, expiresAt: expiresAt);
  }

  /// [rumor] sealed by [signer] and wrapped for [recipient]. NIP-17: one that
  /// disappears has its `expiration` on the wrap, and on the seal in case it
  /// leaks.
  Future<Nip01Event> _wrap(
    Nip01Event rumor,
    String recipient,
    NostrSigner signer,
    int? expiresAt,
  ) async {
    if (expiresAt == null) {
      return giftWrap.toGiftWrap(
        rumor: rumor,
        recipientPubkey: recipient,
        customSigner: signer,
      );
    }
    final expiration = [
      ['expiration', '$expiresAt'],
    ];
    // dostr_nip59 seals without tags
    final seal = await signer.sign(
      Nip01Event(
        pubkey: signer.publicKey,
        kind: GiftWrap.kSealEventKind,
        tags: expiration,
        content: await signer.encryptNip44(
          plaintext: rumor.withoutSig().toJsonString(),
          recipientPubkey: recipient,
        ),
        createdAt: _upToTwoDaysBefore(rumor.createdAt),
      ),
    );
    return giftWrap.wrapSeal(
      recipientPubkey: recipient,
      seal: seal,
      additionalTags: expiration,
      createdAt: _upToTwoDaysBefore(rumor.createdAt),
    );
  }

  static final _random = Random.secure();

  static int _upToTwoDaysBefore(int createdAt) =>
      createdAt - _random.nextInt(2 * 24 * 60 * 60) - 1;

  Future<List<(Nip01Event, UrlSet)>> _wrapForDataKeys(
    Nip01Event rumor,
    List<NostrSigner> keys,
    int? expiresAt,
  ) async {
    final relaySet = UrlSet.explicit(dataRelays);
    return [
      for (final key in keys)
        (await _wrap(rumor, key.publicKey, key, expiresAt), relaySet),
    ];
  }

  /// Wraps for [key] everything the user wrote for themselves: the copy of
  /// each message they sent and the current state. Used by a rotation.
  Future<void> copyTo(NostrSigner key) async {
    final own = [
      for (final conversation in _conversations.values)
        for (final message in conversation.messages)
          if (message.sender == me) message,
    ];
    final relaySet = UrlSet.explicit(dataRelays);
    Future<String> publish(Nip01Event rumor, {int? expiresAt}) async {
      final wrap = await _wrap(rumor, key.publicKey, key, expiresAt);
      _knownWraps.add(wrap.id);
      await store.markWrap(wrap.id);
      await queue.publish(wrap, relaySet: relaySet, account: me);
      return wrap.id;
    }

    for (final message in own) {
      if (_isPast(message.expiresAt)) continue;
      await publish(message.rumor, expiresAt: message.expiresAt);
    }
    for (final MapEntry(key: d, value: entry) in _state.entries.toList()) {
      if (entry.wraps.containsKey(key.publicKey)) continue;
      final wrapId = await publish(
        Nip01Event(
          pubkey: key.publicKey,
          kind: kAppStateKind,
          tags: [
            ['d', d],
          ],
          content: entry.content,
          createdAt: entry.createdAt,
        ),
      );
      if (identical(_state[d], entry)) {
        entry.wraps[key.publicKey] = wrapId;
        await store.putState(d, entry);
      }
    }
  }

  void markRead(Conversation conversation) {
    final last = lastOf(conversation);
    if (last == null || last.createdAt <= readAt(conversation.id)) return;
    _setState(readMarkerOf(conversation.id), '${last.createdAt}');
  }

  void setDraft(String conversationId, String text) =>
      _setState(draftOf(conversationId), text);

  /// What the user sends to the conversation from now on disappears after
  /// [seconds], for the others as for the user, or stays when it is 0.
  void setDisappearAfter(String conversationId, int seconds) {
    if (!canWrite) {
      throw StateError('No data key of the dm scope is reachable here');
    }
    final d = settingsOf(conversationId);
    final settings = {...settingsIn(_state[d]?.content)};
    if (seconds > 0) {
      settings[kDisappearAfter] = seconds;
    } else {
      settings.remove(kDisappearAfter);
    }
    _setState(d, settings.isEmpty ? '' : jsonEncode(settings));
  }

  /// Hides or shows again the messages of [pubkey]. The list is state of the
  /// data keys: the identity signs nothing and nobody else can read it.
  void setBlocked(String pubkey, bool blocked) {
    if (pubkey == me) return;
    if (!canWrite) {
      throw StateError('No data key of the dm scope is reachable here');
    }
    final next = {...this.blocked};
    if (!(blocked ? next.add(pubkey) : next.remove(pubkey))) return;
    _setState(kBlockedState, jsonEncode(next.toList()..sort()));
  }

  /// Publishes a NIP-56 report of [pubkey], public and signed by the
  /// identity. One identity signature.
  Future<void> report(
    String pubkey,
    ReportType type, {
    String details = '',
  }) async {
    final event = await identity.sign(
      Nip01Event(
        pubkey: me,
        kind: kReportKind,
        tags: [
          ['p', pubkey, type.name],
        ],
        content: details,
      ),
    );
    await queue.publish(
      event,
      relaySet: UrlSet.fallback([
        UrlSet.outbox(me),
        UrlSet.explicit(fallbackRelays),
      ]),
      account: me,
    );
  }

  void _setState(String d, String content) {
    final current = _state[d];
    if ((current?.content ?? '') == content) return;
    current?.wraps.forEach(_deleteLater);
    _state[d] = StateEntry(
      createdAt: max(_now(), (current?.createdAt ?? 0) + 1),
      content: content,
      wraps: {},
    );
    _dirtyState.add(d);
    _stateTimer?.cancel();
    _stateTimer = Timer(const Duration(seconds: 2), _flushState);
    _changed();
  }

  Future<void> _flushState() async {
    final keys = writableKeys;
    if (keys.isEmpty) return;
    for (final d in _dirtyState.toList()) {
      final entry = _state[d];
      if (entry == null || !_dirtyState.remove(d)) continue;
      for (final key in keys) {
        final rumor = Nip01Event(
          pubkey: key.publicKey,
          kind: kAppStateKind,
          tags: [
            ['d', d],
          ],
          content: entry.content,
          createdAt: entry.createdAt,
        );
        final wrap = await giftWrap.toGiftWrap(
          rumor: rumor,
          recipientPubkey: key.publicKey,
          customSigner: key,
        );
        _knownWraps.add(wrap.id);
        await store.markWrap(wrap.id);
        // a newer version may have replaced the entry while the signer worked
        if (identical(_state[d], entry)) {
          entry.wraps[key.publicKey] = wrap.id;
        } else {
          _deleteLater(key.publicKey, wrap.id);
        }
        await queue.publish(
          wrap,
          relaySet: UrlSet.explicit(dataRelays),
          account: me,
        );
      }
      if (identical(_state[d], entry)) await store.putState(d, entry);
    }
  }

  void _deleteLater(String dataPubkey, String wrapId) {
    _staleWraps.putIfAbsent(dataPubkey, () => {}).add(wrapId);
    _deletionTimer?.cancel();
    _deletionTimer = Timer(const Duration(seconds: 5), _flushDeletions);
  }

  /// NIP-59: relays delete a kind 1059 whose `p` tag matches the signer of
  /// the kind 5, so the data key deletes its own wraps by their wrap id.
  Future<void> _flushDeletions() async {
    final stale = Map.of(_staleWraps);
    _staleWraps.clear();
    for (final MapEntry(key: dataPubkey, value: wrapIds) in stale.entries) {
      final signer = dataSigners.signerOf(dataPubkey);
      if (signer == null) continue;
      final deletion = await signer.sign(
        Nip01Event(
          pubkey: dataPubkey,
          kind: 5,
          tags: [
            for (final id in wrapIds) ['e', id],
            ['k', '${GiftWrap.kGiftWrapEventKind}'],
          ],
          content: '',
        ),
      );
      await queue.publish(
        deletion,
        relaySet: UrlSet.explicit(dataRelays),
        account: me,
      );
    }
  }

  static int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  void _changed() {
    if (_disposed || _notifyTimer != null) return;
    _notifyTimer = Timer(const Duration(milliseconds: 50), () {
      _notifyTimer = null;
      if (!_disposed) notifyListeners();
    });
  }

  /// Sends what still waits for its timer, then stops listening.
  Future<void> close() async {
    _stateTimer?.cancel();
    _deletionTimer?.cancel();
    _expiryTimer?.cancel();
    await _flushState();
    await _flushDeletions();
    _disposed = true;
    _notifyTimer?.cancel();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    super.dispose();
  }
}
