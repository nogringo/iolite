import 'dart:convert';

import 'package:dostr_nip01/dostr_nip01.dart';

import '../storage/local_store.dart';
import 'models.dart';

/// What the chat keeps on this device: opened rumors, when those that
/// disappear do, where the copies of those the user sent are, what was taken
/// back, the events already opened, and the latest version of each piece of
/// state.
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
    await store.delete(Tables.copies, ids);
  }

  Future<List<Nip01Event>> reactions() async => [
    for (final rumor in (await store.readAll(Tables.reactions)).values)
      ?Nip01Event.tryFromJson(jsonDecode(rumor)),
  ];

  Future<void> putReaction(Nip01Event rumor) =>
      store.write(Tables.reactions, {rumor.id: rumor.toJsonString()});

  Future<void> deleteReactions(Iterable<String> ids) async {
    await store.delete(Tables.reactions, ids);
    await store.delete(Tables.copies, ids);
  }

  /// The event that holds the copy of a sent message or reaction under each
  /// data key, by rumor id.
  Future<Map<String, Map<String, String>>> copies() async => {
    for (final MapEntry(key: id, :value) in (await store.readAll(
      Tables.copies,
    )).entries)
      id: (jsonDecode(value) as Map).cast<String, String>(),
  };

  Future<void> putCopies(String id, Map<String, String> copies) =>
      store.write(Tables.copies, {id: jsonEncode(copies)});

  /// The messages and reactions taken back, each as [deletionOf] names it.
  Future<Set<String>> deletions() async =>
      (await store.readAll(Tables.deletions)).keys.toSet();

  Future<void> markDeleted(Iterable<String> deletions) =>
      store.write(Tables.deletions, {for (final key in deletions) key: ''});

  /// The gift wraps and the events of the data keys already opened.
  Future<Set<String>> knownEvents() async =>
      (await store.readAll(Tables.wraps)).keys.toSet();

  Future<void> markKnown(String eventId) =>
      store.write(Tables.wraps, {eventId: ''});

  Future<Map<String, StateEntry>> state() async => {
    for (final MapEntry(key: name, :value) in (await store.readAll(
      Tables.state,
    )).entries)
      name: ?StateEntry.fromMap(jsonDecode(value) as Map<String, Object?>),
  };

  Future<void> putState(String name, StateEntry entry) =>
      store.write(Tables.state, {name: jsonEncode(entry.toMap())});
}
