import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';

import '../storage/local_file.dart';
import '../storage/asked_files.dart';
import '../storage/local_store.dart';
import 'models.dart';
import 'pending_file.dart';
import 'scheduled.dart';

/// What the chat keeps on this device: opened rumors and their headers, when
/// those that disappear do, where the copies of those the user sent are, what was taken
/// back, the events already opened, how far each relay was read, the files
/// that were opened and those that wait to be sent, the messages to send
/// later, and the latest version of each piece of state.
class ChatStore {
  final LocalStore store;

  ChatStore(this.store);

  Future<List<Nip01Event>> messages() async => [
    for (final rumor in (await store.readAll(Tables.messages)).values)
      ?Nip01Event.tryFromJson(jsonDecode(rumor)),
  ];

  /// Those of [ids] this device has, by id.
  Future<Map<String, Nip01Event>> messagesOf(Iterable<String> ids) async => {
    for (final MapEntry(key: id, value: rumor) in (await store.readMany(
      Tables.messages,
      ids,
    )).entries)
      id: ?Nip01Event.tryFromJson(jsonDecode(rumor)),
  };

  /// What tells every message from the others. A device that kept messages
  /// before their headers said what each follows writes them again once.
  Future<List<MessageHeader>> headers() async {
    final expirations = await this.expirations();
    if (await store.read(Tables.readRelays, _headedKey) == null) {
      await store.write(Tables.headers, {
        for (final rumor in await messages())
          rumor.id: MessageHeader.of(ChatMessage.fromRumor(rumor)).encode(),
      });
      await store.write(Tables.readRelays, {_headedKey: ''});
    }
    final shared = <String, String>{};
    return [
      for (final MapEntry(key: id, value: line) in (await store.readAll(
        Tables.headers,
      )).entries)
        ?MessageHeader.tryDecode(
          id,
          line,
          expiresAt: expirations[id],
          shared: shared,
        ),
    ];
  }

  static const _headedKey = 'messages have headers with what they follow';

  /// When each message that disappears does, in seconds, by rumor id.
  Future<Map<String, int>> expirations() async => {
    for (final MapEntry(key: id, :value) in (await store.readAll(
      Tables.expirations,
    )).entries)
      id: ?int.tryParse(value),
  };

  /// The expiration goes first: a message cut off from it would stay. The
  /// header goes last: without its message, it would show nothing.
  Future<void> putMessage(ChatMessage message) async {
    final header = MessageHeader.of(message);
    if (message.expiresAt case final expiresAt?) {
      await store.write(Tables.expirations, {message.id: '$expiresAt'});
    }
    await store.write(Tables.messages, {
      message.id: message.rumor.toJsonString(),
    });
    await store.write(Tables.headers, {message.id: header.encode()});
  }

  Future<void> deleteMessages(Iterable<String> ids) async {
    await store.delete(Tables.messages, ids);
    await store.delete(Tables.headers, ids);
    await store.delete(Tables.expirations, ids);
    await store.delete(Tables.copies, ids);
    await deleteFiles(ids);
  }

  /// The file of the message [id], decrypted, once a device opened or sent
  /// it.
  Future<LocalFile?> file(String id) => store.file(Tables.files, id);

  /// The messages whose file is on this device, by id.
  Future<Set<String>> filesHere() => store.filesOf(Tables.files);

  /// Gives [file] where it is kept, see [LocalStore.putFile].
  Future<LocalFile> putFile(String id, LocalFile file) =>
      store.putFile(Tables.files, id, file);

  Future<void> deleteFiles(Iterable<String> ids) async {
    await store.deleteFiles(Tables.files, ids);
    await store.delete(Tables.fileKeys, ids);
  }

  /// Deletes the files that no message and no pending file has any more: an app
  /// that stopped at once, or a player that held one, may have left them.
  Future<void> sweepFiles({
    required bool Function(String id) hasMessage,
    required bool Function(String id) isPending,
  }) => Future.wait([
    store.sweepFiles(Tables.files, hasMessage),
    store.sweepFiles(Tables.pendingBlobs, isPending),
  ]);

  /// The private key that uploaded the file of each message, by its id.
  Future<Map<String, String>> fileKeys() => store.readAll(Tables.fileKeys);

  Future<void> putFileKey(String id, String privateKey) =>
      store.write(Tables.fileKeys, {id: privateKey});

  /// What the identity opened that the data keys still have to copy: the
  /// record of each copy, by rumor id.
  Future<Map<String, Map<String, Object?>>> uncopied() async => {
    for (final MapEntry(key: id, :value) in (await store.readAll(
      Tables.uncopied,
    )).entries)
      id: jsonDecode(value) as Map<String, Object?>,
  };

  Future<void> putUncopied(String id, Map<String, Object?> record) =>
      store.write(Tables.uncopied, {id: jsonEncode(record)});

  Future<void> deleteUncopied(Iterable<String> ids) =>
      store.delete(Tables.uncopied, ids);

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

  /// [editedInto] names the version that took the place of a message its
  /// author edited.
  Future<void> markDeleted(
    Iterable<String> deletions, {
    String editedInto = '',
  }) => store.write(Tables.deletions, {
    for (final key in deletions) key: editedInto,
  });

  /// The version that took the place of each message its author edited, by
  /// [deletionOf] the message.
  Future<Map<String, String>> edits() async => {
    for (final MapEntry(:key, :value) in (await store.readAll(
      Tables.deletions,
    )).entries)
      if (value.isNotEmpty) key: value,
  };

  /// The Cashu tokens that a mint said were claimed, see `CashuChecks`.
  Future<Set<String>> claimedTokens() async =>
      (await store.readAll(Tables.claimedTokens)).keys.toSet();

  Future<void> putClaimedToken(String id) =>
      store.write(Tables.claimedTokens, {id: ''});

  /// The gift wraps and the events of the data keys already opened, each with
  /// the id of the rumor it holds, empty for one that holds none worth it.
  Future<Map<String, String>> knownEvents() => store.readAll(Tables.wraps);

  Future<void> markKnown(String eventId, {String rumorId = ''}) =>
      store.write(Tables.wraps, {eventId: rumorId});

  /// What no signer opened yet.
  Future<List<Nip01Event>> unopened() async => [
    for (final event in (await store.readAll(Tables.unopened)).values)
      ?Nip01Event.tryFromJson(jsonDecode(event)),
  ];

  Future<void> putUnopened(Nip01Event event) =>
      store.write(Tables.unopened, {event.id: event.toJsonString()});

  Future<void> deleteUnopened(String eventId) =>
      store.delete(Tables.unopened, [eventId]);

  /// When [relay] last gave all it holds of [lane] since some day, and when
  /// all it holds whatever the day, in seconds.
  Future<({int at, int wholeAt})?> readUpTo(String lane, String relay) async {
    final saved = await store.read(Tables.readRelays, '$lane $relay');
    return switch (saved == null ? null : jsonDecode(saved)) {
      {'at': final int at, 'wholeAt': final int wholeAt} => (
        at: at,
        wholeAt: wholeAt,
      ),
      _ => null,
    };
  }

  Future<void> putReadUpTo(
    String lane,
    String relay, {
    required int at,
    required int wholeAt,
  }) => store.write(Tables.readRelays, {
    '$lane $relay': jsonEncode({'at': at, 'wholeAt': wholeAt}),
  });

  /// The kind 10050 of the identity, as the relays last gave it.
  Future<Nip01Event?> messageRelays() async =>
      switch (await store.read(Tables.readRelays, _messageRelaysKey)) {
        final event? => Nip01Event.tryFromJson(jsonDecode(event)),
        null => null,
      };

  Future<void> putMessageRelays(Nip01Event event) =>
      store.write(Tables.readRelays, {_messageRelaysKey: event.toJsonString()});

  static const _messageRelaysKey = 'message relays';

  /// The kind 10002 of the identity, as the relays last gave it.
  Future<Nip01Event?> relayList() async =>
      switch (await store.read(Tables.readRelays, _relayListKey)) {
        final event? => Nip01Event.tryFromJson(jsonDecode(event)),
        null => null,
      };

  Future<void> putRelayList(Nip01Event event) =>
      store.write(Tables.readRelays, {_relayListKey: event.toJsonString()});

  static const _relayListKey = 'relay list';

  /// When each relay that does not answer first failed, in milliseconds.
  Future<Map<RelayUrl, int>> silentRelays() async {
    final saved = await store.read(Tables.readRelays, _silentRelaysKey);
    if (saved == null) return {};
    return {
      for (final MapEntry(key: url, value: since)
          in (jsonDecode(saved) as Map<String, Object?>).entries)
        ?RelayUrl.tryParse(url): since as int,
    };
  }

  Future<void> putSilentRelays(Map<RelayUrl, int> relays) =>
      store.write(Tables.readRelays, {_silentRelaysKey: jsonEncode(relays)});

  static const _silentRelaysKey = 'silent relays';

  /// What the last check of the file servers found, see `FileCopies`.
  Future<Map<String, Object?>?> fileChecks() async =>
      switch (await store.read(Tables.readRelays, _fileChecksKey)) {
        final checks? => jsonDecode(checks) as Map<String, Object?>,
        null => null,
      };

  Future<void> putFileChecks(Map<String, Object?> checks) =>
      store.write(Tables.readRelays, {_fileChecksKey: jsonEncode(checks)});

  static const _fileChecksKey = 'file checks';

  /// The file servers that refuse encrypted files, see `RefusingServers`.
  Future<Set<String>> refusingServers() async =>
      switch (await store.read(Tables.readRelays, _refusingServersKey)) {
        final servers? => (jsonDecode(servers) as List).cast<String>().toSet(),
        null => {},
      };

  Future<void> putRefusingServers(Set<String> servers) => store.write(
    Tables.readRelays,
    {_refusingServersKey: jsonEncode(servers.toList())},
  );

  static const _refusingServersKey = 'refusing servers';

  /// What the identity signed to read the files sent to it on [origin].
  Future<String?> readToken(String origin) =>
      store.read(Tables.readRelays, 'read token $origin');

  Future<void> putReadToken(String origin, String token) =>
      store.write(Tables.readRelays, {'read token $origin': token});

  /// False on a device whose signers kept the text of what they opened.
  Future<bool> isCacheClean() async =>
      await store.read(Tables.readRelays, _cleanKey) != null;

  Future<void> markCacheClean() =>
      store.write(Tables.readRelays, {_cleanKey: ''});

  static const _cleanKey = 'cache is clean';

  AskedFiles get asked => AskedFiles(store);

  /// Who the identity followed when the relays last told.
  Future<Set<String>> follows() async =>
      (await store.readAll(Tables.follows)).keys.toSet();

  Future<void> putFollows(Set<String> pubkeys) async {
    final gone = (await follows()).difference(pubkeys);
    await store.delete(Tables.follows, gone);
    await store.write(Tables.follows, {for (final key in pubkeys) key: ''});
  }

  Future<List<PendingFile>> pendingFiles({
    required String Function() newKey,
  }) async => [
    for (final file in (await store.readAll(Tables.pendingFiles)).values)
      PendingFile.fromMap(
        jsonDecode(file) as Map<String, Object?>,
        newKey: newKey,
      ),
  ];

  /// [encrypted] goes first: a file without it could never be sent. Gives it
  /// where it is kept.
  Future<LocalFile> putPendingFile(
    PendingFile file,
    LocalFile encrypted,
  ) async {
    final kept = await store.putFile(Tables.pendingBlobs, file.id, encrypted);
    await store.write(Tables.pendingFiles, {file.id: jsonEncode(file.toMap())});
    return kept;
  }

  Future<LocalFile?> pendingBlob(String id) =>
      store.file(Tables.pendingBlobs, id);

  Future<void> deletePendingFile(String id) async {
    await store.delete(Tables.pendingFiles, [id]);
    await store.deleteFiles(Tables.pendingBlobs, [id]);
  }

  Future<List<ScheduledMessage>> scheduled() async => [
    for (final entry in (await store.readAll(Tables.scheduled)).values)
      ScheduledMessage.fromMap(jsonDecode(entry) as Map<String, Object?>),
  ];

  Future<void> putScheduled(ScheduledMessage entry) =>
      store.write(Tables.scheduled, {entry.id: jsonEncode(entry.toMap())});

  Future<void> deleteScheduled(Iterable<String> ids) =>
      store.delete(Tables.scheduled, ids);

  Future<Map<String, StateEntry>> state() async => {
    for (final MapEntry(key: name, :value) in (await store.readAll(
      Tables.state,
    )).entries)
      name: ?StateEntry.fromMap(jsonDecode(value) as Map<String, Object?>),
  };

  Future<void> putState(String name, StateEntry entry) =>
      store.write(Tables.state, {name: jsonEncode(entry.toMap())});

  Future<void> deleteState(String name) => store.delete(Tables.state, [name]);
}
