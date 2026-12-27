import 'dart:typed_data';

import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/file_transfer.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/chat/scheduler_client.dart';
import 'package:iolite/src/storage/local_file.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:pointycastle/export.dart';

extension FilesAsBytes on ChatService {
  Future<void> sendBytes(
    Set<String> others,
    Uint8List bytes, {
    required String mimeType,
    int? width,
    int? height,
    ChatMessage? replyTo,
    FileTransfer? transfer,
  }) async => sendFile(
    others,
    await LocalFile.of(bytes),
    mimeType: mimeType,
    width: width,
    height: height,
    replyTo: replyTo,
    transfer: transfer,
  );

  Future<List<Scheduler>> scheduleBytes(
    Set<String> others,
    Uint8List bytes, {
    required String mimeType,
    required DateTime at,
    int? width,
    int? height,
  }) async => scheduleFile(
    others,
    await LocalFile.of(bytes),
    mimeType: mimeType,
    width: width,
    height: height,
    at: at,
  );

  Future<Uint8List> openBytes(ChatMessage message) async =>
      (await openFile(message)).read();

  Future<Uint8List?> openedBytes(ChatMessage message) async =>
      openedFile(message)?.read();
}

/// AES-GCM as pointycastle does it, which is how iolite encrypted files at
/// first: the tag is at the end.
Uint8List referenceAesGcm({
  required bool encrypt,
  required Uint8List data,
  required Uint8List key,
  required Uint8List nonce,
}) =>
    (GCMBlockCipher(AESEngine())..init(
          encrypt,
          AEADParameters(KeyParameter(key), 128, nonce, Uint8List(0)),
        ))
        .process(data);

/// Does what [store] does, but for what a test changes.
class ForwardingStore implements LocalStore {
  final LocalStore store;

  ForwardingStore(this.store);

  @override
  Future<void> close() => store.close();

  @override
  Future<void> delete(String table, Iterable<String> keys) =>
      store.delete(table, keys);

  @override
  Future<void> deleteByPrefix(String table, String keyPrefix) =>
      store.deleteByPrefix(table, keyPrefix);

  @override
  Future<void> deleteFiles(String table, Iterable<String> keys) =>
      store.deleteFiles(table, keys);

  @override
  Future<LocalFile?> file(String table, String key) => store.file(table, key);

  @override
  Future<Set<String>> filesOf(String table) => store.filesOf(table);

  @override
  Future<LocalFile> putFile(String table, String key, LocalFile file) =>
      store.putFile(table, key, file);

  @override
  Future<String?> read(String table, String key) => store.read(table, key);

  @override
  Future<Map<String, String>> readAll(String table) => store.readAll(table);

  @override
  Future<Map<String, String>> readMany(String table, Iterable<String> keys) =>
      store.readMany(table, keys);

  @override
  Future<void> sweepFiles(String table, bool Function(String key) isKept) =>
      store.sweepFiles(table, isKept);

  @override
  Future<void> write(String table, Map<String, String> records) =>
      store.write(table, records);
}
