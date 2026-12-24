import 'dart:typed_data';

import 'package:dostr_core/dostr_core.dart';
import 'package:iolite/src/profile_editor.dart';
import 'package:iolite/src/storage/asked_files.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

/// Holds a profile, and what was saved of it.
class FakeProfileEditor implements ProfileEditor {
  @override
  final String me = 'ab' * 32;
  @override
  final asked = AskedFiles(SqliteLocalStore.inMemory());
  Nip01Event? current;
  String? notRead;
  String? notSaved;
  final saved =
      <
        ({Nip01Event? current, String name, Uint8List? picture, bool removed})
      >[];

  @override
  Future<Nip01Event?> read() async {
    if (notRead case final reason?) throw ProfileNotReadException(reason);
    return current;
  }

  @override
  Future<void> save({
    required Nip01Event? current,
    required String name,
    Uint8List? picture,
    bool removePicture = false,
  }) async {
    if (notSaved case final reason?) throw Exception(reason);
    saved.add((
      current: current,
      name: name,
      picture: picture,
      removed: removePicture,
    ));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
