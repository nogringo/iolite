import 'dart:convert';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip07/dostr_nip07.dart';
import 'package:dostr_nip55/dostr_nip55.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/signers/signer_codec.dart';

const _factory = Bip340SignerFactory();

void main() {
  late RelayManager relayManager;
  late SignerCodec codec;

  setUp(() {
    relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    codec = SignerCodec(
      relayReqs: RelayReqs(
        relayManager: relayManager,
        eventVerifier: Bip340EventVerifier(),
      ),
      relayPublishes: RelayPublishes(relayManager: relayManager),
      signerFactory: _factory,
      bunkerAuthCallback: (_) {},
    );
  });

  tearDown(() => relayManager.dispose());

  /// What secure storage gives back: the entry after a trip through JSON.
  Object? stored(NostrSigner signer) =>
      jsonDecode(jsonEncode(codec.encode(signer)));

  test('a local key comes back able to sign', () {
    final signer = _factory.createWithNewKeyPair();
    final restored = codec.decode(stored(signer))!;
    expect(restored.publicKey, signer.publicKey);
    expect(restored.canSign, isTrue);
    expect(SignerCodec.kindOf(restored), 'nsec');
    expect(
      SignerCodec.privateKeyOf(restored),
      (signer as Bip340Signer).privateKey,
    );
  });

  test('an external signer comes back without its key', () {
    final pubkey = _factory.createWithNewKeyPair().publicKey;

    final app = codec.decode(
      stored(
        Nip55Signer(
          publicKey: pubkey,
          signerApp: const Nip55SignerApp(package: 'com.example.signer'),
        ),
      ),
    );
    expect(app, isA<Nip55Signer>());
    expect((app as Nip55Signer).signerApp.package, 'com.example.signer');
    expect(SignerCodec.privateKeyOf(app), isNull);

    final extension = codec.decode(stored(Nip07Signer(publicKey: pubkey)));
    expect(extension, isA<Nip07Signer>());
    expect(extension!.publicKey, pubkey);
    expect(SignerCodec.kindOf(extension), 'nip07');
  });

  test('a read-only signer is not kept, and an unknown entry is not read', () {
    expect(codec.encode(_factory.readOnly('a' * 64)), isNull);
    expect(codec.decode({'kind': 'later', 'pubkey': 'a' * 64}), isNull);
    expect(codec.decode('not a map'), isNull);
  });

  test('a profile reads its name and only an https picture', () {
    final profile = Profile.fromContent(
      jsonEncode({
        'name': 'alice',
        'display_name': ' Alice ',
        'picture': 'https://example.com/a.png',
      }),
    );
    expect(profile.name, 'Alice');
    expect(profile.picture, 'https://example.com/a.png');

    final plain = Profile.fromContent(
      jsonEncode({'name': 'bob', 'picture': 'http://example.com/b.png'}),
    );
    expect(plain.name, 'bob');
    expect(plain.picture, isNull);

    expect(Profile.fromContent('not json').name, isNull);
    expect(Profile.fromContent('[]').name, isNull);
  });
}
