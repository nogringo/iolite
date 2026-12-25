import 'package:dostr_core/dostr_core.dart';

/// A signer that may refuse everything, as a person does on their phone.
class MoodySigner implements NostrSigner {
  final NostrSigner signer;
  var refuses = false;

  /// How many times it was asked for something.
  var asked = 0;

  /// What it signed.
  final signed = <Nip01Event>[];

  MoodySigner(this.signer);

  Future<T> _ask<T>(Future<T> Function() request) async {
    asked++;
    return refuses ? throw SignerRequestRejectedException() : await request();
  }

  @override
  String get publicKey => signer.publicKey;

  @override
  bool get canSign => true;

  @override
  Future<Nip01Event> sign(Nip01Event event) => _ask(() async {
    signed.add(event);
    return signer.sign(event);
  });

  @override
  Future<String> encryptNip44({
    required String plaintext,
    required String recipientPubkey,
  }) => _ask(
    () => signer.encryptNip44(
      plaintext: plaintext,
      recipientPubkey: recipientPubkey,
    ),
  );

  @override
  Future<String> decryptNip44({
    required String ciphertext,
    required String senderPubkey,
  }) => _ask(
    () =>
        signer.decryptNip44(ciphertext: ciphertext, senderPubkey: senderPubkey),
  );

  // the tests go on with it
  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
