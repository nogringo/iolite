import 'local_file.dart';

/// Where iolite keeps its data on a device: text records under text keys, in
/// a few named tables. Everything is read by key or whole, so nothing here
/// needs a query. The files are apart, since they weigh too much for a record.
abstract interface class LocalStore {
  Future<String?> read(String table, String key);

  /// The records of those of [keys] that [table] has.
  Future<Map<String, String>> readMany(String table, Iterable<String> keys);

  Future<Map<String, String>> readAll(String table);

  Future<void> write(String table, Map<String, String> records);

  Future<void> delete(String table, Iterable<String> keys);

  Future<void> deleteByPrefix(String table, String keyPrefix);

  /// The file [key] of [table], null when there is none.
  Future<LocalFile?> file(String table, String key);

  /// The keys of the files of [table].
  Future<Set<String>> filesOf(String table);

  /// Keeps [file] as the one [key] of [table], and gives it where it is kept. A
  /// temporary one moves there, any other is copied.
  Future<LocalFile> putFile(String table, String key, LocalFile file);

  Future<void> deleteFiles(String table, Iterable<String> keys);

  /// Deletes the files of [table] whose key [isKept] refuses, and what a write
  /// that was cut short left.
  Future<void> sweepFiles(String table, bool Function(String key) isKept);

  Future<void> close();
}

abstract final class Tables {
  static const messages = 'messages';
  static const headers = 'headers';
  static const expirations = 'expirations';
  static const copies = 'copies';
  static const deliveries = 'deliveries';
  static const deletions = 'deletions';
  static const reactions = 'reactions';
  static const wraps = 'wraps';
  static const unopened = 'unopened';
  static const readRelays = 'read_relays';
  static const follows = 'follows';
  static const pendingFiles = 'pending_files';
  static const pendingBlobs = 'pending_blobs';
  static const files = 'files';
  static const fileKeys = 'file_keys';
  static const uncopied = 'uncopied';
  static const scheduled = 'scheduled';
  static const state = 'state';
  static const dataEvents = 'data_events';
  static const dataKeyList = 'data_key_list';
  static const privateRelays = 'private_relays';
  static const decryptions = 'decryptions';
  static const publishQueue = 'publish_queue';
  static const wrapKeys = 'wrap_keys';
  static const push = 'push';
  static const names = 'names';
  static const profiles = 'profiles';
  static const claimedTokens = 'claimed_tokens';

  static const all = [
    messages,
    headers,
    expirations,
    copies,
    deliveries,
    deletions,
    reactions,
    wraps,
    unopened,
    readRelays,
    follows,
    pendingFiles,
    pendingBlobs,
    files,
    fileKeys,
    uncopied,
    scheduled,
    state,
    dataEvents,
    dataKeyList,
    privateRelays,
    decryptions,
    publishQueue,
    wrapKeys,
    push,
    names,
    profiles,
    claimedTokens,
  ];
}

/// The first key after those that start with [prefix], which must not be
/// empty.
String endOfPrefix(String prefix) {
  final last = prefix.codeUnitAt(prefix.length - 1);
  return prefix.substring(0, prefix.length - 1) + String.fromCharCode(last + 1);
}
