import 'package:dostr_signer/dostr_signer.dart';

import 'local_store.dart';

/// Keeps what the signers decrypted, so a wrap asks its signer once per device.
class LocalDecryptionCache implements DecryptionCache {
  final LocalStore store;

  LocalDecryptionCache(this.store);

  @override
  Future<String?> load({required String accountPubkey, required String key}) =>
      store.read(Tables.decryptions, '$accountPubkey:$key');

  @override
  Future<void> save({
    required String accountPubkey,
    required String key,
    required String plaintext,
  }) => store.write(Tables.decryptions, {'$accountPubkey:$key': plaintext});

  @override
  Future<void> clear({required String accountPubkey}) =>
      store.deleteByPrefix(Tables.decryptions, '$accountPubkey:');
}
