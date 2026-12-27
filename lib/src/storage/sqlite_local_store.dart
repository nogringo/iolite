import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'local_file.dart';
import 'local_store.dart';

/// A SQLite database, with its files in a folder beside it.
class SqliteLocalStore implements LocalStore {
  final Database _db;

  /// Null in memory, until there is a file.
  Directory? _folder;
  final bool _isInMemory;

  late final _put = _db.prepare(
    'INSERT OR REPLACE INTO records (tbl, key, value) VALUES (?, ?, ?)',
  );
  late final _delete = _db.prepare(
    'DELETE FROM records WHERE tbl = ? AND key = ?',
  );

  late final _read = _db.prepare(
    'SELECT value FROM records WHERE tbl = ? AND key = ?',
  );

  SqliteLocalStore._(this._db, this._folder) : _isInMemory = _folder == null {
    _db.execute('PRAGMA journal_mode = WAL');
    // a draft or a key list that was replaced must not stay in the free pages
    _db.execute('PRAGMA secure_delete = ON');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS records (
        tbl TEXT NOT NULL,
        key TEXT NOT NULL,
        value TEXT NOT NULL,
        PRIMARY KEY (tbl, key)
      ) STRICT, WITHOUT ROWID;
    ''');
  }

  factory SqliteLocalStore.open(String path) =>
      SqliteLocalStore._(sqlite3.open(path), folderOf(path));

  factory SqliteLocalStore.inMemory() =>
      SqliteLocalStore._(sqlite3.openInMemory(), null);

  /// Where the database at [path] has its files.
  static Directory folderOf(String path) =>
      Directory('${p.withoutExtension(path)}_files');

  @override
  Future<String?> read(String table, String key) async => _valueOf(table, key);

  String? _valueOf(String table, String key) =>
      _read.select([table, key]).firstOrNull?['value'] as String?;

  @override
  Future<Map<String, String>> readMany(
    String table,
    Iterable<String> keys,
  ) async => {for (final key in keys) key: ?_valueOf(table, key)};

  @override
  Future<Map<String, String>> readAll(String table) async => {
    for (final row in _db.select(
      'SELECT key, value FROM records WHERE tbl = ?',
      [table],
    ))
      row['key'] as String: row['value'] as String,
  };

  @override
  Future<void> write(String table, Map<String, String> records) async =>
      _transaction(() {
        records.forEach((key, value) => _put.execute([table, key, value]));
      });

  @override
  Future<void> delete(String table, Iterable<String> keys) async =>
      _transaction(() {
        for (final key in keys) {
          _delete.execute([table, key]);
        }
      });

  @override
  Future<void> deleteByPrefix(String table, String keyPrefix) async =>
      _db.execute(
        'DELETE FROM records WHERE tbl = ? AND key >= ? AND key < ?',
        [table, keyPrefix, endOfPrefix(keyPrefix)],
      );

  static final _fileKey = RegExp(r'^[0-9a-f]+$');

  /// A key comes from a message, so nothing but hex may name a file.
  File _fileAt(Directory folder, String table, String key) {
    if (!_fileKey.hasMatch(key)) {
      throw ArgumentError.value(key, 'key', 'Not hex');
    }
    return File(p.join(folder.path, table, key));
  }

  /// Files were records in base64 at first: one leaves its record once it is
  /// asked for.
  @override
  Future<LocalFile?> file(String table, String key) => onDisk(() async {
    if (_folder case final folder?) {
      final file = _fileAt(folder, table, key);
      if (await file.exists()) return LocalFile.at(file.path);
    }
    final record = _valueOf(table, key);
    if (record == null) return null;
    final file = await putFile(
      table,
      key,
      await LocalFile.of(base64.decode(record)),
    );
    await delete(table, [key]);
    return file;
  });

  @override
  Future<Set<String>> filesOf(String table) => onDisk(() async {
    final folder = _folder;
    final files = folder == null ? null : Directory(p.join(folder.path, table));
    return {
      ...(await readAll(table)).keys,
      if (files != null && await files.exists())
        await for (final file in files.list(followLinks: false))
          if (p.basename(file.path) case final key when _fileKey.hasMatch(key))
            key,
    };
  });

  @override
  Future<LocalFile> putFile(String table, String key, LocalFile file) =>
      onDisk(() async {
        final folder = _folder ??= await Directory.systemTemp.createTemp(
          'iolite_store_',
        );
        final to = _fileAt(folder, table, key);
        await to.parent.create(recursive: true);
        if (file.isTemporary) {
          try {
            await File(file.path).rename(to.path);
            await file.discard();
            return await LocalFile.at(to.path);
          } on FileSystemException {
            // on another disk, as /tmp may be
          }
        }
        final part = File('${to.path}.part');
        try {
          await File(file.path).copy(part.path);
          await part.rename(to.path);
        } catch (_) {
          await deleteEntry(part);
          rethrow;
        }
        await file.discard();
        return LocalFile.at(to.path);
      });

  @override
  Future<void> deleteFiles(String table, Iterable<String> keys) async {
    if (_folder case final folder?) {
      for (final key in keys) {
        await deleteEntry(_fileAt(folder, table, key));
      }
    }
    await delete(table, keys);
  }

  @override
  Future<void> sweepFiles(String table, bool Function(String key) isKept) =>
      onDisk(() async {
        final folder = _folder;
        if (folder == null) return;
        final files = Directory(p.join(folder.path, table));
        if (!files.existsSync()) return;
        // at once: a file written from now on is not one to sweep
        for (final file in files.listSync(followLinks: false)) {
          final key = p.basename(file.path);
          if (!_fileKey.hasMatch(key) || !isKept(key)) await deleteEntry(file);
        }
      });

  void _transaction(void Function() body) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      body();
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  @override
  Future<void> close() async {
    _read.close();
    _put.close();
    _delete.close();
    _db.close();
    if (_isInMemory) await _folder?.delete(recursive: true);
  }
}
