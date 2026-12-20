import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'signer_codec.dart';

/// The identities this device keeps in secure storage, and which of them is
/// logged in.
class SavedIdentities {
  static const _key = 'iolite_identities';

  /// Where the only identity was kept before a device could hold several.
  static const _singleKey = 'iolite_identity';

  final FlutterSecureStorage storage;
  final SignerCodec codec;
  final _entries = <String, Map<String, String?>>{};

  SavedIdentities({required this.storage, required this.codec});

  /// In the order they were added.
  List<String> get pubkeys => _entries.keys.toList();

  /// The signer of the identity that was logged in at the last launch.
  Future<NostrSigner?> restore() async {
    final saved = await storage.read(key: _key);
    if (saved != null) {
      final json = jsonDecode(saved) as Map<String, dynamic>;
      for (final entry in json['identities'] as List) {
        _hold(Map<String, String?>.from(entry as Map));
      }
      return codec.decode(_entries[json['active']]);
    }
    final single = await storage.read(key: _singleKey);
    if (single == null) return null;
    final pubkey = _hold(Map<String, String?>.from(jsonDecode(single) as Map));
    await _save(pubkey);
    await storage.delete(key: _singleKey);
    return codec.decode(_entries[pubkey]);
  }

  /// Keeps [signer] as the logged identity. Throws an [ArgumentError] for a
  /// signer of a kind that cannot be restored.
  Future<void> add(NostrSigner signer) async {
    final entry = codec.encode(signer);
    if (entry == null) {
      throw ArgumentError('This kind of signer cannot be kept');
    }
    await _save(_hold(entry));
  }

  /// The signer of [pubkey], for the caller to end. Null for an identity this
  /// device does not keep.
  NostrSigner? signerOf(String pubkey) => codec.decode(_entries[pubkey]);

  /// The signer of [pubkey], which becomes the logged identity. Null for an
  /// identity this device does not keep.
  Future<NostrSigner?> select(String pubkey) async {
    final signer = codec.decode(_entries[pubkey]);
    if (signer != null) await _save(pubkey);
    return signer;
  }

  /// Forgets [pubkey]. The signer of the identity that is logged in instead,
  /// null when none is left.
  Future<NostrSigner?> remove(String pubkey) async {
    _entries.remove(pubkey);
    final next = _entries.keys.firstOrNull;
    final signer = codec.decode(_entries[next]);
    await _save(signer == null ? null : next);
    return signer;
  }

  String _hold(Map<String, String?> entry) {
    final pubkey = entry['pubkey']!;
    _entries[pubkey] = entry;
    return pubkey;
  }

  Future<void> _save(String? active) => storage.write(
    key: _key,
    value: jsonEncode({
      'active': active,
      'identities': _entries.values.toList(),
    }),
  );
}
