import 'dart:async';
import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter/foundation.dart';

import '../calls/call_signals.dart' show kCallWrapKind;
import '../chat/relay_watch.dart';
import '../storage/local_store.dart';
import 'background_run.dart';
import 'push_payload.dart';
import 'push_subscriptions.dart' show PushSubscriptions;

/// Listens to the message relays of the identities whose pushes no app of the
/// device receives, and gives what comes as a push would. It needs no session,
/// so it also works for the other identities and after a reboot.
class LiveConnection {
  final LocalStore store;
  final BackgroundRun background;
  final RelayManager relayManager;
  final RelayReqs reqs;

  /// The signer of an identity, for this to end. Null for one that left.
  final NostrSigner? Function(String pubkey) signerOf;

  /// Completes once what came is dealt with.
  final Future<void> Function(String pubkey, PushPayload payload) onPush;

  final _listeners = <String, _Listener>{};

  LiveConnection({
    required this.store,
    required this.background,
    required this.relayManager,
    required this.reqs,
    required this.signerOf,
    required this.onPush,
  });

  Future<void> open() async {
    for (final MapEntry(:key, value: saved) in (await store.readAll(
      Tables.push,
    )).entries) {
      if (!key.startsWith(_prefix)) continue;
      _listen(key.substring(_prefix.length), {
        for (final relay in jsonDecode(saved) as List)
          ?RelayUrl.tryParse(relay as String),
      });
    }
    await _run();
  }

  /// [PushSubscriptions] has its own entry for an identity in the same table.
  static const _prefix = 'live:';

  Iterable<String> get pubkeys => _listeners.keys;

  bool has(String pubkey) => _listeners.containsKey(pubkey);

  /// Listens to [relays], and no other, for [pubkey].
  Future<void> listen(String pubkey, Set<RelayUrl> relays) async {
    if (setEquals(_listeners[pubkey]?.relays, relays)) return;
    _listen(pubkey, relays);
    await store.write(Tables.push, {
      '$_prefix$pubkey': jsonEncode(relays.toList()),
    });
    await _run();
  }

  void _listen(String pubkey, Set<RelayUrl> relays) {
    final signer = signerOf(pubkey);
    if (signer == null) return;
    unawaited(_listeners[pubkey]?.close());
    _listeners[pubkey] = _Listener(
      relayManager: relayManager,
      reqs: reqs,
      signer: signer,
      relays: relays,
      onEvent: (event, {required mayBeOld}) => unawaited(
        background.whileAwake(
          () => onPush(pubkey, PushedEvent(event, mayBeOld: mayBeOld)),
        ),
      ),
    )..open();
  }

  Future<void> remove(String pubkey) async {
    final listener = _listeners.remove(pubkey);
    if (listener == null) return;
    await store.delete(Tables.push, ['$_prefix$pubkey']);
    await _run();
    await listener.close();
  }

  /// Tries now the relays that were out of reach or refused.
  void wake() {
    for (final listener in _listeners.values) {
      listener.wake();
    }
    // none before [open], which does not mean that none is wanted
    if (_listeners.isNotEmpty) unawaited(background.keep());
  }

  Future<void> _run() =>
      _listeners.isEmpty ? background.stop() : background.keep();
}

/// What comes for one identity on its message relays.
class _Listener {
  final RelayManager relayManager;
  final RelayReqs reqs;
  final NostrSigner signer;
  final Set<RelayUrl> relays;

  /// Gets each event once. One that [mayBeOld] was maybe there before iolite
  /// started.
  final void Function(Nip01Event event, {required bool mayBeOld}) onEvent;

  /// NIP-59 dates a wrap up to two days before it is sent.
  static const _backdating = 49 * 60 * 60;

  final _watches = <RelayUrl, RelayWatch>{};
  final _caughtUp = <RelayUrl>{};
  final _refusing = <RelayUrl>{};
  final _reading = <RelayReq>{};

  /// When each relay was last asked for what it holds, in seconds.
  final _readAt = <RelayUrl, int>{};

  /// The dates of the events given, by id.
  final _given = <String, int>{};
  var _closed = false;

  _Listener({
    required this.relayManager,
    required this.reqs,
    required this.signer,
    required this.relays,
    required this.onEvent,
  });

  void open() => relays.forEach(_watch);

  Filter get _filter => Filter(
    kinds: [GiftWrap.kGiftWrapEventKind, kCallWrapKind],
    pTags: [signer.publicKey],
  );

  void _watch(RelayUrl relay) {
    _watches[relay] = RelayWatch(
      relayManager: relayManager,
      reqs: reqs,
      relays: [relay],
      // [_read] gives the rest
      filter: _filter..limit = 1,
      auth: AuthPolicy.allow(signer),
      onEvent: (event) => _give(relay, event),
      onOutcomes: _onOutcomes,
    )..open();
  }

  void _onOutcomes(RelayUrl relay, RelayOutcomes outcomes) {
    final status = outcomes[relay]?.status;
    if (status == RelayRequestStatus.closed) _refusing.add(relay);
    if (status != RelayRequestStatus.eose) {
      _caughtUp.remove(relay);
    } else if (_caughtUp.add(relay)) {
      // the first time, and each time its connection comes back
      unawaited(_read(relay));
    }
  }

  Future<void> _read(RelayUrl relay) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final req = reqs.req(
      relays: {
        relay: [_filter..since = (_readAt[relay] ?? now) - _backdating],
      },
      auth: AuthPolicy.allow(signer),
      timeout: const Duration(seconds: 30),
    );
    _reading.add(req);
    await for (final received in req.events) {
      _give(relay, received.event);
    }
    final outcome = (await req.done)[relay];
    _reading.remove(req);
    if (_closed) return;
    // what a relay did not give is asked again when its connection comes back
    outcome?.status == RelayRequestStatus.eose
        ? _readAt[relay] = now
        : _readAt[relay] ??= now;
    _given.removeWhere((_, createdAt) => createdAt < now - 2 * _backdating);
  }

  void _give(RelayUrl relay, Nip01Event event) {
    if (_closed || _given.containsKey(event.id)) return;
    _given[event.id] = event.createdAt;
    onEvent(event, mayBeOld: !_readAt.containsKey(relay));
  }

  void wake() {
    for (final relay in relays) {
      if (!_refusing.remove(relay)) {
        _watches[relay]!.retryNow();
        continue;
      }
      unawaited(_watches[relay]!.close());
      _watch(relay);
    }
  }

  Future<void> close() async {
    _closed = true;
    await Future.wait([
      for (final watch in _watches.values) watch.close(),
      for (final req in _reading) req.close(),
    ]);
    await signer.dispose();
  }
}
