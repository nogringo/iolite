import 'dart:async';
import 'dart:convert';

import 'package:collection/collection.dart' show groupBy;
import 'package:dostr_core/dostr_core.dart';

import '../storage/local_store.dart';
import 'data_events.dart';
import 'data_outbox.dart';

/// What the last check of a relay found.
class _Check {
  /// When it was, in milliseconds.
  final int at;

  /// The events the relay gave then, by id.
  final Set<String> given;

  /// It lost events that it had, and was sent all of them again.
  final bool hasLost;

  /// It lost some again after that.
  final bool forgets;

  const _Check({
    required this.at,
    this.given = const {},
    this.hasLost = false,
    this.forgets = false,
  });

  _Check.fromJson(Map<String, Object?> json)
    : at = json['at'] as int,
      given = {...(json['given'] as List).cast<String>()},
      hasLost = json['hasLost'] as bool,
      forgets = json['forgets'] as bool;

  Map<String, Object?> toJson() => {
    'at': at,
    'given': given.toList(),
    'hasLost': hasLost,
    'forgets': forgets,
  };
}

/// Asks each data relay from time to time for some of the events it took: it
/// may purge them, or start again from an empty database. One that lacks some
/// is sent all of them again.
class DataRelayChecks {
  final RelayReqs reqs;
  final LocalStore store;
  final DataOutbox outbox;

  /// The signer of a data key, null when this device does not reach it.
  final NostrSigner? Function(String dataPubkey) signerOf;

  /// How long a relay is left alone after a check.
  final Duration every;

  /// [forgetful] changed.
  final void Function() onChanged;

  final _checks = <RelayUrl, _Check>{};
  final _asking = <RelayReq>{};
  Future<void>? _running;
  var _closed = false;

  static const _checksKey = 'checks';

  /// A relay that purges by age loses the oldest first.
  static const _oldest = 20;
  static const _others = 30;

  DataRelayChecks({
    required this.reqs,
    required this.store,
    required this.outbox,
    required this.signerOf,
    required this.every,
    required this.onChanged,
  });

  /// The relays that lost what they took more than once.
  Set<RelayUrl> get forgetful => {
    for (final relay in outbox.relays)
      if (_checks[relay]?.forgets ?? false) relay,
  };

  Future<void> open() async {
    final saved = await store.read(Tables.privateRelays, _checksKey);
    if (saved == null) return;
    (jsonDecode(saved) as Map<String, Object?>).forEach((url, check) {
      final relay = RelayUrl.tryParse(url);
      if (relay == null) return;
      _checks[relay] = _Check.fromJson(check as Map<String, Object?>);
    });
  }

  /// Checks the relays whose turn has come. To call once they were read, or
  /// what another device replaced or deleted would seem lost.
  Future<void> run() => _running ??= _run().whenComplete(() => _running = null);

  /// Gives another chance to the [forgetful] relays.
  Future<void> forgive() => _drop((_, check) => check.forgets);

  Future<void> _run() async {
    final relays = outbox.relays;
    await _drop((relay, _) => !relays.contains(relay));
    await Future.wait(relays.map(_check));
  }

  Future<void> _check(RelayUrl relay) async {
    final last = _checks[relay];
    if (last != null && (last.forgets || !_isDue(last))) return;
    // it does not have everything yet, or will not
    if (!outbox.wasSentAll(relay) || outbox.refusalOf(relay) != null) return;
    final asked = await outbox.sampleOf(
      relay,
      keys: {
        for (final pubkey in outbox.keys())
          if (signerOf(pubkey) != null) pubkey,
      },
      oldest: _oldest,
      others: _others,
    );
    if (_closed || asked.isEmpty) return;
    final missing = await _missingFrom(relay, asked);
    if (_closed || missing == null) return;
    final hadLost = last?.hasLost ?? false;
    if (missing.isEmpty) {
      return _save(
        relay,
        _Check(
          at: _now(),
          given: {for (final event in asked) event.id},
          hasLost: hadLost,
        ),
      );
    }
    // another device may not have sent it there yet: that is not a loss
    final hasLost = await _hadOneOf(missing, relay, last);
    if (hasLost && hadLost) {
      await _save(relay, _Check(at: _now(), hasLost: true, forgets: true));
      return onChanged();
    }
    // the next launch checks again when this one is cut short
    if (!await outbox.sendAllAgain(relay)) return;
    await _save(relay, _Check(at: _now(), hasLost: hasLost || hadLost));
  }

  /// The events of [asked] that [relay] does not give, null when it did not
  /// answer.
  Future<List<Nip01Event>?> _missingFrom(
    RelayUrl relay,
    List<Nip01Event> asked,
  ) async {
    final given = <String, int>{};
    for (final MapEntry(key: pubkey, value: events) in groupBy(
      asked,
      (event) => event.pubkey,
    ).entries) {
      final signer = signerOf(pubkey);
      if (_closed || signer == null) return null;
      final req = reqs.req(
        relays: {
          relay: [
            Filter(
              ids: [
                for (final event in events)
                  if (event.kind != kDataStateKind) event.id,
              ],
            ),
            // by address: another device may have just replaced one
            Filter(
              kinds: [kDataStateKind],
              authors: [pubkey],
              dTags: [
                for (final event in events)
                  if (event.kind == kDataStateKind) event.dTag ?? '',
              ],
            ),
          ],
        },
        auth: AuthPolicy.allow(signer),
        timeout: const Duration(seconds: 30),
      );
      _asking.add(req);
      await for (final received in req.events) {
        given[DataOutbox.keyOf(received.event)] = received.event.createdAt;
      }
      final outcome = (await req.done)[relay];
      _asking.remove(req);
      if (outcome?.status != RelayRequestStatus.eose) return null;
    }
    return [
      for (final event in asked)
        if (DataOutbox.keyOf(event) case final key
            when outbox.holds(key) && (given[key] ?? -1) < event.createdAt)
          event,
    ];
  }

  Future<bool> _hadOneOf(
    List<Nip01Event> events,
    RelayUrl relay,
    _Check? last,
  ) async {
    for (final event in events) {
      if (last?.given.contains(event.id) ?? false) return true;
      if (await outbox.wasTaken(event.id, relay)) return true;
    }
    return false;
  }

  bool _isDue(_Check check) => _now() - check.at >= every.inMilliseconds;

  static int _now() => DateTime.now().millisecondsSinceEpoch;

  Future<void> _drop(bool Function(RelayUrl relay, _Check check) test) async {
    final before = _checks.length;
    _checks.removeWhere(test);
    if (_checks.length != before) await _write();
  }

  Future<void> _save(RelayUrl relay, _Check check) {
    _checks[relay] = check;
    return _write();
  }

  Future<void> _write() =>
      store.write(Tables.privateRelays, {_checksKey: jsonEncode(_checks)});

  Future<void> close() async {
    _closed = true;
    await Future.wait([for (final req in _asking) req.close()]);
    await _running;
  }
}
