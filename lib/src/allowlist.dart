import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'storage/local_store.dart';

/// The pubkeys of a public list of those that take part in good faith on
/// Nostr. It puts their message requests before the others, and does no more:
/// someone on it is still a stranger to the user, and a friend who just
/// arrived on Nostr is not on it.
///
/// It is downloaded whole: to ask about one pubkey would tell a server who
/// writes to the user.
class Allowlist extends ChangeNotifier {
  static const _pubkeysKey = 'allowlist';
  static const _readAtKey = 'allowlist_read_at';
  static const _maxAge = Duration(days: 1);
  static final _pubkey = RegExp(r'^[0-9a-f]{64}$', multiLine: true);

  final LocalStore store;
  final http.Client client;
  final Uri source;

  /// For the whole list to come.
  final Duration timeout;
  final DateTime Function() _now;

  var _pubkeys = const <String>{};

  /// When the list was last downloaded, by this device or in a past session.
  DateTime? _readAt;
  late final Future<void> _saved = _readSaved();
  Future<void>? _update;

  Allowlist({
    required this.store,
    required this.client,
    required this.source,
    this.timeout = const Duration(minutes: 1),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  bool has(String pubkey) => _pubkeys.contains(pubkey);

  /// Reads the copy this device keeps, then downloads the list when that copy
  /// is a day old. A download that fails leaves the copy as it is.
  Future<void> keepUp() =>
      _update ??= _keepUp().whenComplete(() => _update = null);

  Future<void> _keepUp() async {
    await _saved;
    final age = switch (_readAt) {
      final readAt? => _now().difference(readAt),
      null => null,
    };
    // a clock set back would otherwise keep the copy until it catches up
    if (age != null && !age.isNegative && age < _maxAge) return;
    try {
      final response = await client.get(source).timeout(timeout);
      if (response.statusCode != 200) return;
      final pubkeys = _pubkeysIn(response.body);
      if (pubkeys.isEmpty) return;
      _show(pubkeys, _now());
      await store.write(Tables.state, {
        _pubkeysKey: pubkeys.join('\n'),
        _readAtKey: '${_readAt!.millisecondsSinceEpoch}',
      });
    } on Exception {
      // tried again when the app is next in front
    }
  }

  Future<void> _readSaved() async {
    final saved = await store.readMany(Tables.state, [_pubkeysKey, _readAtKey]);
    final readAt = int.tryParse(saved[_readAtKey] ?? '');
    final pubkeys = _pubkeysIn(saved[_pubkeysKey] ?? '');
    if (readAt == null || pubkeys.isEmpty) return;
    _show(pubkeys, DateTime.fromMillisecondsSinceEpoch(readAt));
  }

  void _show(Set<String> pubkeys, DateTime readAt) {
    _pubkeys = pubkeys;
    _readAt = readAt;
    notifyListeners();
  }

  static Set<String> _pubkeysIn(String text) => {
    for (final match in _pubkey.allMatches(text)) match[0]!,
  };
}
