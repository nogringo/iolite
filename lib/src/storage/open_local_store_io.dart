import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'local_store.dart';
import 'sqlite_local_store.dart';

Future<String> _pathOf(String name) async {
  final directory = await getApplicationSupportDirectory();
  return p.join(directory.path, '$name.sqlite');
}

Future<LocalStore> openLocalStore(String name) async =>
    SqliteLocalStore.open(await _pathOf(name));

/// Deletes the store [name], which must be closed.
Future<void> deleteLocalStore(String name) async {
  final path = await _pathOf(name);
  for (final suffix in const ['', '-wal', '-shm', '-journal']) {
    final file = File('$path$suffix');
    if (await file.exists()) await file.delete();
  }
}
