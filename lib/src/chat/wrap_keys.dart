import 'dart:async';
import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';

import '../signers/signer_codec.dart';
import '../storage/local_store.dart';
import 'models.dart';

/// A gift wrap, and the random key that signed it.
typedef KeyedWrap = ({Nip01Event event, NostrSigner key});

/// Queues gift wraps, and keeps the random key of each while it may be sent:
/// some relays take a wrap only from who authenticates (NIP-42). They already
/// have the pubkey of that key, so they do not learn who wrote.
///
/// The relays that the user lets know who writes get the wrap a second time,
/// from the identity. The queue holds it apart, under [openAccountOf], so that
/// the other relays of the recipient learn nothing.
class WrapKeys {
  final LocalStore store;
  final PublishQueue queue;
  final RelayManager relayManager;
  final LocalSignerFactory signerFactory;

  /// By the id of their wrap, as [_watches].
  final _keys = <String, NostrSigner>{};
  final _watches = <String, StreamSubscription<QueuedPublish?>>{};

  /// Those being queued again for the relays that know who writes.
  final _opening = <String>{};

  WrapKeys({
    required this.store,
    required this.queue,
    required this.relayManager,
    required this.signerFactory,
  });

  /// The account in the queue of the wraps that [account] sends under its name.
  static String openAccountOf(String account) => '$_openPrefix$account';

  static const _openPrefix = 'open:';

  /// Reads the keys of the wraps that were on their way when the app closed.
  Future<void> open() async {
    final saved = await store.readAll(Tables.wrapKeys);
    for (final MapEntry(key: wrapId, :value) in saved.entries) {
      final wrap = jsonDecode(value) as Map<String, Object?>;
      final {'account': account as String, 'key': key as String} = wrap;
      _keys[wrapId] = signerFactory.create(key);
      _follow(wrapId, account, relayUrlsIn(wrap['openTo']));
    }
  }

  NostrSigner? operator [](String wrapId) => _keys[wrapId];

  /// How the event [id] that the queue holds under [account] authenticates
  /// while [identity] is logged in. Null when it is no wrap.
  AuthPolicy? authPolicyOf(String id, String? account, NostrSigner? identity) {
    if (account != null && account.startsWith(_openPrefix)) {
      return identity != null && account == openAccountOf(identity.publicKey)
          ? AuthPolicy.require(identity)
          : const AuthPolicy.never();
    }
    final key = _keys[id];
    return key == null ? null : AuthPolicy.allow(key);
  }

  /// Queues [wrap] under [account], the identity that wrote it. Those of its
  /// relays that are in [openTo] learn that it did.
  Future<void> publish(
    KeyedWrap wrap, {
    required UrlSet relaySet,
    required String account,
    required Set<RelayUrl> openTo,
  }) async {
    final (:event, :key) = wrap;
    _watches.remove(event.id)?.cancel();
    _keys[event.id] = key;
    await store.write(Tables.wrapKeys, {
      event.id: jsonEncode({
        'account': account,
        'key': SignerCodec.privateKeyOf(key),
        if (openTo.isNotEmpty) 'openTo': [...openTo],
      }),
    });
    try {
      await queue.publish(event, relaySet: relaySet, account: account);
    } finally {
      _follow(event.id, account, openTo);
    }
  }

  /// Takes the wrap [wrapId] of [account] out of the queue.
  Future<void> remove(String wrapId, {required String account}) async {
    await queue.remove(wrapId, account: account);
    await queue.remove(wrapId, account: openAccountOf(account));
  }

  void _follow(String wrapId, String account, Set<RelayUrl> openTo) {
    _watches[wrapId] = queue.watch(wrapId, account: account).listen((record) {
      if (record != null && record.attempts > 0) _closeConnections(record);
      if (record != null) unawaited(_sendOpenly(record, account, openTo));
      if (!_mayBeSent(record)) _forget(wrapId);
    });
  }

  /// Queues the wrap of [record] for those of [openTo] that its recipient
  /// names, once the queue knows which ones they are.
  Future<void> _sendOpenly(
    QueuedPublish record,
    String account,
    Set<RelayUrl> openTo,
  ) async {
    final Nip01Event(id: wrapId) = record.event;
    final relays = openTo.intersection({...record.relays});
    if (relays.isEmpty ||
        record.ackedRelays.isNotEmpty ||
        hasExpired(record.event) ||
        !_opening.add(wrapId)) {
      return;
    }
    final openAccount = openAccountOf(account);
    try {
      final sent = await queue.get(wrapId, account: openAccount);
      relays.removeAll([...?sent?.relays]);
      // it was sent again or removed meanwhile
      if (relays.isEmpty || !_keys.containsKey(wrapId)) return;
      await queue.publish(
        record.event,
        relaySet: UrlSet.explicit([...relays]),
        account: openAccount,
      );
    } on StateError {
      // the queue closed: the next launch does it
    } finally {
      _opening.remove(wrapId);
    }
  }

  /// No other wrap uses them, and each would stay open for minutes.
  void _closeConnections(QueuedPublish record) {
    for (final relay in record.relays) {
      unawaited(
        relayManager.closeConnection(
          RelayConnectionKey.authenticated(relay, record.event.pubkey),
        ),
      );
    }
  }

  /// The user may send again a wrap that failed. The key of one that
  /// disappears is not kept for that: it opens the wrap.
  static bool _mayBeSent(QueuedPublish? record) => switch (record?.status) {
    QueuedPublishStatus.pending => true,
    QueuedPublishStatus.failed => expirationOf(record!.event) == null,
    _ => false,
  };

  void _forget(String wrapId) {
    _watches.remove(wrapId)?.cancel();
    _keys.remove(wrapId);
    unawaited(store.delete(Tables.wrapKeys, [wrapId]));
  }
}
