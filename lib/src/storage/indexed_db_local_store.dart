import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'local_store.dart';

class IndexedDbLocalStore implements LocalStore {
  // to bump when [Tables.all] gets a table
  static const _version = 2;

  final web.IDBDatabase _db;

  IndexedDbLocalStore._(this._db);

  static Future<IndexedDbLocalStore> open(String name) async {
    final request = web.window.indexedDB.open(name, _version);
    request.onupgradeneeded = ((web.Event _) {
      final db = request.result as web.IDBDatabase;
      for (final table in Tables.all) {
        if (!db.objectStoreNames.contains(table)) db.createObjectStore(table);
      }
    }).toJS;
    return IndexedDbLocalStore._(await _result(request) as web.IDBDatabase);
  }

  @override
  Future<String?> read(String table, String key) async {
    final value = await _result(
      _db.transaction(table.toJS).objectStore(table).get(key.toJS),
    );
    return (value as JSString?)?.toDart;
  }

  @override
  Future<Map<String, String>> readAll(String table) async {
    final store = _db.transaction(table.toJS).objectStore(table);
    final keys = store.getAllKeys();
    final values = await _result(store.getAll()) as JSArray<JSString>;
    final keyList = (keys.result as JSArray<JSString>).toDart;
    final valueList = values.toDart;
    return {
      for (var i = 0; i < keyList.length; i++)
        keyList[i].toDart: valueList[i].toDart,
    };
  }

  @override
  Future<void> write(String table, Map<String, String> records) {
    final transaction = _db.transaction(table.toJS, 'readwrite');
    final store = transaction.objectStore(table);
    records.forEach((key, value) => store.put(value.toJS, key.toJS));
    return _completion(transaction);
  }

  @override
  Future<void> delete(String table, Iterable<String> keys) {
    final transaction = _db.transaction(table.toJS, 'readwrite');
    final store = transaction.objectStore(table);
    for (final key in keys) {
      store.delete(key.toJS);
    }
    return _completion(transaction);
  }

  @override
  Future<void> deleteByPrefix(String table, String keyPrefix) {
    final transaction = _db.transaction(table.toJS, 'readwrite');
    transaction
        .objectStore(table)
        .delete(
          web.IDBKeyRange.bound(
            keyPrefix.toJS,
            endOfPrefix(keyPrefix).toJS,
            false,
            true,
          ),
        );
    return _completion(transaction);
  }

  @override
  Future<void> close() async => _db.close();

  static Future<JSAny?> _result(web.IDBRequest request) {
    final completer = Completer<JSAny?>();
    request.onsuccess = ((web.Event _) => completer.complete(
      request.result,
    )).toJS;
    request.onerror = ((web.Event _) => completer.completeError(
      StateError('IndexedDB: ${request.error?.message}'),
    )).toJS;
    return completer.future;
  }

  static Future<void> _completion(web.IDBTransaction transaction) {
    final completer = Completer<void>();
    void fail(web.Event _) {
      if (completer.isCompleted) return;
      completer.completeError(
        StateError('IndexedDB: ${transaction.error?.message}'),
      );
    }

    transaction.oncomplete = ((web.Event _) => completer.complete()).toJS;
    transaction.onerror = fail.toJS;
    transaction.onabort = fail.toJS;
    return completer.future;
  }
}
