import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:path/path.dart' as p;

import 'local_file_exceptions.dart';

/// The most a file sent may weigh. It goes from disk to disk.
const kMaxFileBytes = 100 * 1000 * 1000;

const _prefix = 'iolite_media_';

/// A folder in clear that [deleteTemporaryFiles] deletes at the next launch, if
/// nothing did before.
Future<Directory> newTemporaryFolder() =>
    Directory.systemTemp.createTemp(_prefix);

/// Deletes what an app that stopped at once left on the disk.
Future<void> deleteTemporaryFiles() async {
  final List<FileSystemEntity> entries;
  try {
    // at once: what is written from now on is in use
    entries = Directory.systemTemp.listSync(followLinks: false);
  } on FileSystemException {
    return;
  }
  for (final entry in entries) {
    if (p.basename(entry.path).startsWith(_prefix)) await deleteEntry(entry);
  }
}

Future<void> deleteEntry(FileSystemEntity entry) async {
  try {
    await entry.delete(recursive: true);
  } on FileSystemException {
    // deleted already, or of someone else
  }
}

/// Runs [body], and says what the disk refused as a [LocalFileException].
Future<T> onDisk<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on FileSystemException catch (e) {
    throw LocalFileException(e.osError?.message ?? e.message);
  }
}

/// A file on the disk of this device. One that iolite made for a moment is
/// temporary: it has a folder of its own, and moves where it is kept.
class LocalFile {
  final String path;
  final int length;

  const LocalFile._(this.path, this.length);

  static Future<LocalFile> at(String path) =>
      onDisk(() async => LocalFile._(path, await File(path).length()));

  /// Where a temporary file goes.
  static Future<String> newPath() =>
      onDisk(() async => p.join((await newTemporaryFolder()).path, 'file'));

  /// A temporary file that holds [bytes].
  static Future<LocalFile> of(Uint8List bytes) => onDisk(() async {
    final path = await newPath();
    await File(path).writeAsBytes(bytes);
    return LocalFile._(path, bytes.length);
  });

  /// A temporary file that holds [data], and tells [onWritten] how much it has.
  /// Throws a [FileOverLimitException] over [maxBytes], and leaves nothing when
  /// it throws, but what came before [data] was cut when [onCut] takes it.
  ///
  /// [after] is one that was cut: [data] goes on from there, in the same file.
  static Future<LocalFile> write(
    Stream<List<int>> data, {
    LocalFile? after,
    int? maxBytes,
    void Function(int length)? onWritten,
    void Function(LocalFile cut)? onCut,
  }) => onDisk(() async {
    final path = after?.path ?? await newPath();
    var length = after?.length ?? 0;
    try {
      final file = await File(path).open(mode: FileMode.writeOnlyAppend);
      try {
        await for (final piece in data) {
          length += piece.length;
          if (maxBytes != null && length > maxBytes) {
            throw const FileOverLimitException();
          }
          await file.writeFrom(piece);
          onWritten?.call(length);
        }
      } finally {
        await file.close();
      }
    } catch (e) {
      final isCut = e is! FileOverLimitException && e is! FileSystemException;
      if (onCut != null && isCut && length > 0) {
        onCut(LocalFile._(path, length));
      } else {
        await deleteEntry(File(path).parent);
      }
      rethrow;
    }
    return LocalFile._(path, length);
  });

  /// A temporary file that [fill] writes at the path it gets. Leaves nothing
  /// when it throws.
  static Future<LocalFile> filled(
    Future<void> Function(String path) fill,
  ) async {
    final path = await newPath();
    try {
      await fill(path);
      return await LocalFile.at(path);
    } catch (_) {
      await deleteEntry(File(path).parent);
      rethrow;
    }
  }

  /// A temporary file that takes the place of the one at [path].
  static Future<LocalFile> take(String path) => onDisk(() async {
    final to = await newPath();
    await File(path).rename(to);
    return LocalFile.at(to);
  });

  bool get isTemporary => p.basename(p.dirname(path)).startsWith(_prefix);

  /// What it takes in memory.
  int get inMemory => 0;

  ImageProvider get image => FileImage(File(path));

  Future<Uint8List> read() => onDisk(File(path).readAsBytes);

  /// Its first [count] bytes, or all of it when it has fewer.
  Future<Uint8List> start(int count) => onDisk(() async {
    final file = await File(path).open();
    try {
      return await file.read(count);
    } finally {
      await file.close();
    }
  });

  Stream<Uint8List> openRead() => File(path)
      .openRead()
      .map((piece) => piece is Uint8List ? piece : Uint8List.fromList(piece));

  /// A temporary file with the same content.
  Future<LocalFile> copy() => onDisk(() async {
    final to = await newPath();
    await File(path).copy(to);
    return LocalFile.at(to);
  });

  /// Fills the file at [uri] with it.
  Future<void> writeTo(Uri uri) =>
      onDisk(() => File(path).openRead().pipe(File.fromUri(uri).openWrite()));

  /// Lets [body] read and write it a few bytes at a time.
  Future<T> edit<T>(T Function(FileBytes bytes) body) => onDisk(() async {
    final file = await File(path).open(mode: FileMode.append);
    try {
      return body(FileBytes._(file, length));
    } finally {
      await file.close();
    }
  });

  /// Deletes it when it is temporary. One that is kept leaves with its record.
  Future<void> discard() async {
    if (isTemporary) await deleteEntry(File(path).parent);
  }
}

/// The bytes of a file, by their place in it.
class FileBytes {
  final RandomAccessFile _file;
  final int length;

  FileBytes._(this._file, this.length);

  Uint8List read(int at, int count) {
    _file.setPositionSync(at);
    return _file.readSync(count);
  }

  void write(int at, Uint8List bytes) {
    _file
      ..setPositionSync(at)
      ..writeFromSync(bytes);
  }
}
