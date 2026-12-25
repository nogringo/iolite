import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/painting.dart';

import 'local_file_exceptions.dart';

/// The most a file sent may weigh: Web Crypto encrypts it in one go, in memory.
const kMaxFileBytes = 25 * 1000 * 1000;

/// A file a page holds in memory: a browser gives it no disk.
class LocalFile {
  final Uint8List _bytes;

  const LocalFile._(this._bytes);

  static Future<LocalFile> of(Uint8List bytes) async => LocalFile._(bytes);

  /// One that holds [data], and tells [onWritten] how much it has. Throws a
  /// [FileOverLimitException] over [maxBytes]. [onCut] gets what came before
  /// [data] was cut, and [after] is such a file, from which [data] goes on.
  static Future<LocalFile> write(
    Stream<List<int>> data, {
    LocalFile? after,
    int? maxBytes,
    void Function(int length)? onWritten,
    void Function(LocalFile cut)? onCut,
  }) async {
    final bytes = BytesBuilder(copy: false);
    if (after != null) bytes.add(after._bytes);
    try {
      await for (final piece in data) {
        bytes.add(piece);
        if (maxBytes != null && bytes.length > maxBytes) {
          throw const FileOverLimitException();
        }
        onWritten?.call(bytes.length);
      }
    } on FileOverLimitException {
      rethrow;
    } catch (_) {
      if (bytes.isNotEmpty) onCut?.call(LocalFile._(bytes.takeBytes()));
      rethrow;
    }
    return LocalFile._(bytes.takeBytes());
  }

  /// A page writes to no path.
  static Future<LocalFile> filled(Future<void> Function(String path) fill) =>
      throw UnsupportedError('No disk');

  /// A page reads no path.
  static Future<LocalFile> take(String path) =>
      throw UnsupportedError('No disk');

  int get length => _bytes.length;

  /// What it takes in memory.
  int get inMemory => _bytes.length;

  ImageProvider get image => MemoryImage(_bytes);

  Future<Uint8List> read() async => _bytes;

  /// Its first [count] bytes, or all of it when it has fewer.
  Future<Uint8List> start(int count) async =>
      Uint8List.sublistView(_bytes, 0, min(count, _bytes.length));

  Stream<Uint8List> openRead() => Stream.value(_bytes);

  /// Another file with the same content.
  Future<LocalFile> copy() async => LocalFile._(Uint8List.fromList(_bytes));

  /// A page writes to no path.
  Future<void> writeTo(Uri uri) => throw UnsupportedError('No disk');

  /// Lets [body] read and write it a few bytes at a time.
  Future<T> edit<T>(T Function(FileBytes bytes) body) async =>
      body(FileBytes._(_bytes));

  Future<void> discard() async {}
}

/// The bytes of a file, by their place in it.
class FileBytes {
  final Uint8List _bytes;

  FileBytes._(this._bytes);

  int get length => _bytes.length;

  Uint8List read(int at, int count) =>
      Uint8List.sublistView(_bytes, at, min(at + count, length));

  void write(int at, Uint8List bytes) => _bytes.setAll(at, bytes);
}
