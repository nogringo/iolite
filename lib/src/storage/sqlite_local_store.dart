import 'package:sqlite3/sqlite3.dart';

import 'local_store.dart';

class SqliteLocalStore implements LocalStore {
  final Database _db;

  late final _put = _db.prepare(
    'INSERT OR REPLACE INTO records (tbl, key, value) VALUES (?, ?, ?)',
  );
  late final _delete = _db.prepare(
    'DELETE FROM records WHERE tbl = ? AND key = ?',
  );

  late final _read = _db.prepare(
    'SELECT value FROM records WHERE tbl = ? AND key = ?',
  );

  SqliteLocalStore._(this._db) {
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
      SqliteLocalStore._(sqlite3.open(path));

  factory SqliteLocalStore.inMemory() =>
      SqliteLocalStore._(sqlite3.openInMemory());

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
  }
}
