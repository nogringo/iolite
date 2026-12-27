import 'dart:async';
import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';

import '../deletions.dart';
import '../publish_refusals.dart';
import '../storage/local_store.dart';
import 'data_events.dart';

/// Sends what the data keys sign to the private relays of the identity, and
/// keeps it on this device: a relay that joins the list gets the same events,
/// without asking a signer or the relays that left.
class DataOutbox {
  final LocalStore store;
  final PublishQueue queue;

  /// The identity, whose queue holds the events.
  final String account;

  /// The data keys whose events a new relay gets.
  final Set<String> Function() keys;

  /// [refusalOf] changed.
  final void Function() onChanged;

  /// A relay that refused a data key took one of its events.
  final void Function() onTaken;

  /// Where the events go. [fill] brings the new ones up to date.
  List<RelayUrl> relays = const [];

  /// The relays that were sent all this device keeps, null before the first
  /// time.
  Set<RelayUrl>? _filled;
  final _kept = <String>{};

  /// Why a relay refuses the events of one kind by one key, see [_laneOf].
  final _refused = <String, Map<RelayUrl, String>>{};

  /// The delivery of the last event of each key and kind.
  final _deliveries = <String, StreamSubscription<QueuedPublish?>>{};
  Future<void> _work = Future.value();
  var _closed = false;

  static const _filledKey = 'filled';
  static const _refusedKey = 'refused';

  DataOutbox({
    required this.store,
    required this.queue,
    required this.account,
    required this.keys,
    required this.onChanged,
    required this.onTaken,
  });

  /// False until [fill] ran on this device with all it has to keep.
  bool get wasFilled => _filled != null;

  /// Whether [fill] sent [relay] all this device keeps.
  bool wasSentAll(RelayUrl relay) => _filled?.contains(relay) ?? false;

  /// Why [relay] refuses a data key, as it said it.
  String? refusalOf(RelayUrl relay) =>
      _refused.values.map((refused) => refused[relay]).nonNulls.firstOrNull;

  Future<void> open() async {
    if (await store.read(Tables.privateRelays, _filledKey) case final saved?) {
      _filled = {
        for (final url in jsonDecode(saved) as List)
          ?RelayUrl.tryParse(url as String),
      };
    }
    if (await store.read(Tables.privateRelays, _refusedKey) case final saved?) {
      (jsonDecode(saved) as Map).forEach((lane, refused) {
        _refused[lane as String] = {
          for (final MapEntry(key: url, :value) in (refused as Map).entries)
            ?RelayUrl.tryParse(url as String): value as String,
        };
      });
    }
    final expired = <String>[];
    for (final MapEntry(:key, :value) in (await store.readAll(
      Tables.dataEvents,
    )).entries) {
      _isExpired(_eventOf(value)) ? expired.add(key) : _kept.add(key);
    }
    await store.delete(Tables.dataEvents, expired);
  }

  bool holds(String? eventId) => _kept.contains(eventId);

  bool holdsState(String dataPubkey, String? d) =>
      _kept.contains(addressOfState(dataPubkey, d ?? ''));

  /// Sends [event] to [relays]. Without any yet, it waits here for [fill].
  Future<void> publish(Nip01Event event) async {
    final relays = this.relays;
    if (relays.isNotEmpty) {
      await queue.publish(
        event,
        relaySet: UrlSet.explicit(relays),
        account: account,
      );
      _watch(event);
    }
    await keep(event);
    // the relays changed meanwhile, and [fill] may have run before [keep]
    if (!identical(relays, this.relays)) await publish(event);
  }

  /// Sends [relays] again the event [eventId], which this device keeps.
  Future<void> sendAgain(String eventId) async {
    final kept = await store.read(Tables.dataEvents, eventId);
    if (kept == null) return;
    // the queue never asks again a relay that refused
    await queue.remove(eventId, account: account);
    await publish(_eventOf(kept));
  }

  /// Keeps [event], which a data key signed here or on another device.
  Future<void> keep(Nip01Event event) async {
    final key = keyOf(event);
    if (event.kind == kDataStateKind) {
      final kept = await store.read(Tables.dataEvents, key);
      if (kept != null && _eventOf(kept).createdAt > event.createdAt) return;
    }
    _kept.add(key);
    await store.write(Tables.dataEvents, {key: event.toJsonString()});
  }

  /// All this device keeps that [dataPubkey] signed.
  Future<List<DeletionTarget>> targetsBy(String dataPubkey) async => [
    for (final value in (await store.readAll(Tables.dataEvents)).values)
      if (_eventOf(value) case final event when event.pubkey == dataPubkey)
        ...targetsOf(event),
  ];

  /// Forgets events by their id, and states by their address.
  Future<void> forget(Iterable<String> eventIdsAndAddresses) async {
    _kept.removeAll(eventIdsAndAddresses);
    await store.delete(Tables.dataEvents, eventIdsAndAddresses);
  }

  /// Sends what this device keeps to those of [relays] that were not sent it
  /// yet. Unless [isWhole], there is more to keep, and the next call sends it
  /// all again.
  Future<void> fill({bool isWhole = true}) => _serially(() async {
    final filling = {...relays};
    for (final refused in _refused.values) {
      refused.removeWhere((relay, _) => !filling.contains(relay));
    }
    await _saveRefused();
    final gained = filling.difference(_filled ?? const {});
    if (!await _send(gained) || !isWhole) return;
    _filled = filling;
    await store.write(Tables.privateRelays, {
      _filledKey: jsonEncode(filling.toList()),
    });
  });

  /// Some of the events of [keys] that [relay] should hold: the [oldest], and
  /// [others] at random. Those that expire are left out, since a relay may
  /// drop them early.
  Future<List<Nip01Event>> sampleOf(
    RelayUrl relay, {
    required Set<String> keys,
    required int oldest,
    required int others,
  }) async {
    final kept = [
      for (final value in (await store.readAll(Tables.dataEvents)).values)
        if (_eventOf(value) case final event
            when keys.contains(event.pubkey) &&
                event.getFirstTag('expiration') == null)
          event,
    ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final picked = [
      ...kept.take(oldest),
      ...(kept.skip(oldest).toList()..shuffle()).take(others),
    ];
    return [
      for (final event in picked)
        if (!await _isOwed(event.id, relay)) event,
    ];
  }

  /// Whether the queue did not get [relay] to take the event [eventId].
  Future<bool> _isOwed(String eventId, RelayUrl relay) async {
    final record = await queue.get(eventId, account: account);
    return record != null &&
        record.relays.contains(relay) &&
        !record.ackedRelays.contains(relay);
  }

  /// Whether [relay] took the event [eventId], as long as the queue remembers.
  Future<bool> wasTaken(String eventId, RelayUrl relay) async =>
      (await queue.get(
        eventId,
        account: account,
      ))?.ackedRelays.contains(relay) ??
      false;

  /// Sends [relay] all this device keeps, what it took already included, and
  /// says whether it got to the end before [close].
  Future<bool> sendAllAgain(RelayUrl relay) async {
    var isDone = false;
    await _serially(() async {
      isDone = await _send({relay}, evenTaken: true);
    });
    return isDone;
  }

  /// Sends again what the relays refused.
  Future<void> retry() => _serially(() async {
    final refused = Map.of(_refused);
    _refused.clear();
    onChanged();
    for (final MapEntry(key: lane, value: relays) in refused.entries) {
      if (!await _send(relays.keys.toSet(), lane: lane)) return;
    }
    await _saveRefused();
  });

  /// Queues what this device keeps for [relays], and says whether it got to
  /// the end before [close]. What they all took is left out, unless
  /// [evenTaken].
  Future<bool> _send(
    Set<RelayUrl> relays, {
    String? lane,
    bool evenTaken = false,
  }) async {
    if (relays.isEmpty) return true;
    final keys = this.keys();
    final last = <String, Nip01Event>{};
    for (final value in (await store.readAll(Tables.dataEvents)).values) {
      if (_closed) return false;
      final event = _eventOf(value);
      if (!keys.contains(event.pubkey) || _isExpired(event)) continue;
      if (lane != null && _laneOf(event) != lane) continue;
      final record = await queue.get(event.id, account: account);
      if (!evenTaken &&
          record != null &&
          relays.every(record.ackedRelays.contains)) {
        continue;
      }
      // the queue never asks again a relay that took it or refused
      final isSettled =
          record != null &&
          relays.any(
            (relay) =>
                record.terminalErrors.containsKey(relay) ||
                evenTaken && record.ackedRelays.contains(relay),
          );
      if (isSettled) await queue.remove(event.id, account: account);
      await queue.publish(
        event,
        relaySet: UrlSet.explicit(
          {...relays, if (isSettled) ...record.remainingRelays}.toList(),
        ),
        account: account,
      );
      last[_laneOf(event)] = event;
    }
    if (_closed) return false;
    last.values.forEach(_watch);
    return true;
  }

  void _watch(Nip01Event event) {
    if (_closed) return;
    final lane = _laneOf(event);
    _deliveries[lane]?.cancel();
    _deliveries[lane] = queue.watch(event.id, account: account).listen((
      record,
    ) {
      if (record != null) _onDelivery(lane, record);
    });
  }

  void _onDelivery(String lane, QueuedPublish record) {
    if (_closed) return;
    final refused = _refused.putIfAbsent(lane, () => {});
    final taken = refused.keys.where(record.ackedRelays.contains).toSet();
    refused.removeWhere((relay, _) => taken.contains(relay));
    var changed = taken.isNotEmpty;
    for (final relay in relays) {
      final refusal = refusalIn(record, relay);
      if (refusal == null || refused[relay] == refusal) continue;
      refused[relay] = refusal;
      changed = true;
    }
    if (!changed) return;
    onChanged();
    unawaited(
      _serially(() async {
        // it refused the events before this one
        if (taken.isNotEmpty && !await _send(taken, lane: lane)) return;
        await _saveRefused();
      }),
    );
    if (taken.isNotEmpty) onTaken();
  }

  Future<void> _saveRefused() =>
      store.write(Tables.privateRelays, {_refusedKey: jsonEncode(_refused)});

  Future<void> _serially(Future<void> Function() work) =>
      _work = _work.then((_) async {
        if (!_closed) await work();
      });

  Future<void> close() async {
    _closed = true;
    for (final delivery in _deliveries.values) {
      await delivery.cancel();
    }
    await _work;
  }

  static Nip01Event _eventOf(String json) =>
      Nip01Event.fromJson(jsonDecode(json) as Map);

  /// What [event] is kept under: an id, or the address of a state.
  static String keyOf(Nip01Event event) => event.kind == kDataStateKind
      ? addressOfState(event.pubkey, event.dTag ?? '')
      : event.id;

  /// A relay may take one kind and not the other, or one key and not another.
  static String _laneOf(Nip01Event event) => '${event.kind}:${event.pubkey}';

  static bool _isExpired(Nip01Event event) {
    final expiresAt = int.tryParse(event.getFirstTag('expiration') ?? '');
    return expiresAt != null &&
        expiresAt * 1000 <= DateTime.now().millisecondsSinceEpoch;
  }
}
