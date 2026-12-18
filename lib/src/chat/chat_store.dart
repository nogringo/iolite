import 'dart:convert';

import 'package:dostr_nip01/dostr_nip01.dart';

import '../storage/local_store.dart';
import 'models.dart';

/// What the chat keeps on this device: opened rumors, when those that
/// disappear do, the wraps already handled, and the latest version of each
/// piece of state.
class ChatStore {
  final LocalStore store;

  ChatStore(this.store);

  Future<List<Nip01Event>> messages() async => [
    for (final rumor in (await store.readAll(Tables.messages)).values)
      ?Nip01Event.tryFromJson(jsonDecode(rumor)),
  ];

  /// When each message that disappears does, in seconds, by rumor id.
  Future<Map<String, int>> expirations() async => {
    for (final MapEntry(key: id, :value) in (await store.readAll(
      Tables.expirations,
    )).entries)
      id: ?int.tryParse(value),
  };

  /// The expiration goes first: a message cut off from it would stay.
  Future<void> putMessage(Nip01Event rumor, {int? expiresAt}) async {
    if (expiresAt != null) {
      await store.write(Tables.expirations, {rumor.id: '$expiresAt'});
    }
    await store.write(Tables.messages, {rumor.id: rumor.toJsonString()});
  }

  Future<void> deleteMessages(Iterable<String> ids) async {
    await store.delete(Tables.messages, ids);
    await store.delete(Tables.expirations, ids);
  }

  Future<Set<String>> knownWraps() async =>
      (await store.readAll(Tables.wraps)).keys.toSet();

  Future<void> markWrap(String wrapId) =>
      store.write(Tables.wraps, {wrapId: ''});

  Future<Map<String, StateEntry>> state() async => {
    for (final MapEntry(key: d, :value) in (await store.readAll(
      Tables.state,
    )).entries)
      d: ?StateEntry.fromMap(jsonDecode(value) as Map<String, Object?>),
  };

  Future<void> putState(String d, StateEntry entry) =>
      store.write(Tables.state, {d: jsonEncode(entry.toMap())});
}
