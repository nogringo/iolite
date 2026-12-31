import 'dart:async';
import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';

import 'storage/local_store.dart';

/// The last kind 0 read of each person, kept on this device so that names and
/// pictures show at the next launch before a relay answers.
class KeptProfiles {
  final LocalStore? _store;
  final _held = <String, ({Nip01Event event, DateTime readAt})>{};

  /// Keeps them until the app stops, without a [LocalStore].
  KeptProfiles([this._store]);

  /// How long someone who no longer shows is kept.
  static const _stay = Duration(days: 30);

  /// How often the date of a profile that did not change is written.
  static const _dated = Duration(days: 1);

  static Future<KeptProfiles> open(LocalStore store) async {
    final kept = KeptProfiles(store);
    final now = DateTime.now();
    final gone = <String>[];
    final records = await store.readAll(Tables.profiles);
    for (final MapEntry(key: pubkey, :value) in records.entries) {
      final record = jsonDecode(value) as Map;
      final readAt = DateTime.fromMillisecondsSinceEpoch(record['at'] as int);
      if (now.difference(readAt) > _stay) {
        gone.add(pubkey);
      } else {
        final event = Nip01Event.fromJson(record['event'] as Map);
        kept._held[pubkey] = (event: event, readAt: readAt);
      }
    }
    if (gone.isNotEmpty) await store.delete(Tables.profiles, gone);
    return kept;
  }

  Iterable<Nip01Event> get events => _held.values.map((held) => held.event);

  /// Keeps [event], unless it is the one held or an older one. Whether it took
  /// its place.
  bool take(Nip01Event event) {
    final held = _held[event.pubkey];
    if (held != null && event.id == held.event.id) {
      if (DateTime.now().difference(held.readAt) > _dated) put(event);
      return false;
    }
    if (held != null && event.createdAt < held.event.createdAt) return false;
    put(event);
    return true;
  }

  void put(Nip01Event event) {
    final now = DateTime.now();
    _held[event.pubkey] = (event: event, readAt: now);
    final writing = _store?.write(Tables.profiles, {
      event.pubkey: jsonEncode({
        'at': now.millisecondsSinceEpoch,
        'event': event.toJson(),
      }),
    });
    // one that was not written is read from the relays at the next launch
    writing?.ignore();
  }

  Future<void> clear() async {
    final pubkeys = _held.keys.toList();
    _held.clear();
    await _store?.delete(Tables.profiles, pubkeys);
  }
}
