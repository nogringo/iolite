import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../signers/signer_codec.dart';

/// The data keys this device can reach, for one identity.
///
/// The list event says which keys exist. This says how to use them here: a
/// private key, a signer app, an extension or a bunker connection, kept in
/// secure storage and never published.
class DataSigners {
  final FlutterSecureStorage storage;
  final String identityPubkey;
  final SignerCodec codec;
  final DecryptionCache cache;

  final _signers = <String, CachedNostrSigner>{};

  DataSigners({
    required this.storage,
    required this.identityPubkey,
    required this.codec,
    required this.cache,
  });

  String get _key => keyOf(identityPubkey);

  /// Where secure storage keeps those of an identity.
  static String keyOf(String identityPubkey) =>
      'iolite_data_signers_$identityPubkey';

  Iterable<NostrSigner> get all => _signers.values;

  NostrSigner? signerOf(String pubkey) => _signers[pubkey];

  bool has(String pubkey) => _signers.containsKey(pubkey);

  Future<void> restore() async {
    final saved = await storage.read(key: _key);
    if (saved == null) return;
    final entries = jsonDecode(saved);
    if (entries is! List) return;
    for (final entry in entries) {
      final signer = codec.decode(entry);
      if (signer != null) _hold(signer);
    }
  }

  /// Keeps [signer] for later sessions. Throws an [ArgumentError] for the
  /// identity itself: a data key must not be able to speak for the user.
  Future<void> add(NostrSigner signer) async {
    if (signer.publicKey == identityPubkey) {
      throw ArgumentError('The identity cannot be its own data key');
    }
    await _signers.remove(signer.publicKey)?.dispose();
    _hold(signer);
    await _save();
  }

  Future<void> remove(String pubkey) async {
    await _signers.remove(pubkey)?.dispose();
    await _save();
  }

  /// The signers, for the caller to end.
  List<NostrSigner> release() {
    final signers = [for (final cached in _signers.values) cached.signer];
    _signers.clear();
    return signers;
  }

  Future<void> dispose() async {
    for (final signer in _signers.values) {
      await signer.dispose();
    }
    _signers.clear();
  }

  void _hold(NostrSigner signer) =>
      _signers[signer.publicKey] = CachedNostrSigner(signer, cache: cache);

  Future<void> _save() => storage.write(
    key: _key,
    value: jsonEncode([
      for (final cached in _signers.values) ?codec.encode(cached.signer),
    ]),
  );
}
