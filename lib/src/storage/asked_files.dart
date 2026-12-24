import 'dart:convert';

import 'local_store.dart';

/// What the files asked of the user are for.
sealed class FilesPurpose {
  const FilesPurpose();
}

/// To be sent to [others].
class ForConversation extends FilesPurpose {
  final Set<String> others;

  const ForConversation(this.others);
}

/// The picture of the profile, next to the [name] typed so far.
class ForProfile extends FilesPurpose {
  final String name;

  const ForProfile(this.name);
}

/// Keeps what a screen of the system asks the user files for, while it is open:
/// Android may end iolite meanwhile.
class AskedFiles {
  final LocalStore _store;

  const AskedFiles(this._store);

  static const _key = 'asked files';

  Future<FilesPurpose?> read() async {
    final kept = await _store.read(Tables.readRelays, _key);
    return switch (kept == null ? null : jsonDecode(kept)) {
      {'others': final List<dynamic> others} => ForConversation(
        others.cast<String>().toSet(),
      ),
      {'name': final String name} => ForProfile(name),
      _ => null,
    };
  }

  Future<void> put(FilesPurpose? purpose) => purpose == null
      ? _store.delete(Tables.readRelays, [_key])
      : _store.write(Tables.readRelays, {
          _key: jsonEncode(switch (purpose) {
            ForConversation(:final others) => {'others': others.toList()},
            ForProfile(:final name) => {'name': name},
          }),
        });
}
