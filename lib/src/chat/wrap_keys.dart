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
class WrapKeys {
  final LocalStore store;
  final PublishQueue queue;
  final RelayManager relayManager;
  final LocalSignerFactory signerFactory;

  /// By the id of their wrap, as [_watches].
  final _keys = <String, NostrSigner>{};
  final _watches = <String, StreamSubscription<QueuedPublish?>>{};

  WrapKeys({
    required this.store,
    required this.queue,
    required this.relayManager,
    required this.signerFactory,
  });

  /// Reads the keys of the wraps that were on their way when the app closed.
  Future<void> open() async {
    final saved = await store.readAll(Tables.wrapKeys);
    for (final MapEntry(key: wrapId, :value) in saved.entries) {
      final {'account': account, 'key': key} = (jsonDecode(value) as Map)
          .cast<String, String>();
      _keys[wrapId] = signerFactory.create(key);
      _follow(wrapId, account);
    }
  }

  NostrSigner? operator [](String wrapId) => _keys[wrapId];

  /// Queues [wrap] under [account], the identity that wrote it.
  Future<void> publish(
    KeyedWrap wrap, {
    required UrlSet relaySet,
    required String account,
  }) async {
    final (:event, :key) = wrap;
    _watches.remove(event.id)?.cancel();
    _keys[event.id] = key;
    await store.write(Tables.wrapKeys, {
      event.id: jsonEncode({
        'account': account,
        'key': SignerCodec.privateKeyOf(key),
      }),
    });
    try {
      await queue.publish(event, relaySet: relaySet, account: account);
    } finally {
      _follow(event.id, account);
    }
  }

  void _follow(String wrapId, String account) {
    _watches[wrapId] = queue.watch(wrapId, account: account).listen((record) {
      if (record != null && record.attempts > 0) _closeConnections(record);
      if (!_mayBeSent(record)) _forget(wrapId);
    });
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
