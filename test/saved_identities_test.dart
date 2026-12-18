import 'dart:convert';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip07/dostr_nip07.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/signers/saved_identities.dart';
import 'package:iolite/src/signers/signer_codec.dart';

const _factory = Bip340SignerFactory();
const _storage = FlutterSecureStorage();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelayManager relayManager;
  late SignerCodec codec;

  /// What a launch finds: nothing in memory, only what storage kept.
  SavedIdentities launch() => SavedIdentities(storage: _storage, codec: codec);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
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

  test('nothing kept, nobody logged in', () async {
    final identities = launch();

    expect(await identities.restore(), isNull);
    expect(identities.pubkeys, isEmpty);
  });

  test('a second identity is kept next to the first', () async {
    final first = _factory.createWithNewKeyPair();
    final second = _factory.createWithNewKeyPair();
    final identities = launch();
    await identities.add(first);
    await identities.add(second);

    final relaunched = launch();
    final restored = await relaunched.restore();

    expect(restored?.publicKey, second.publicKey);
    expect(relaunched.pubkeys, [first.publicKey, second.publicKey]);
  });

  test('the identity moved to is the one the next launch logs in', () async {
    final first = _factory.createWithNewKeyPair();
    final second = _factory.createWithNewKeyPair();
    final identities = launch();
    await identities.add(first);
    await identities.add(second);

    final selected = await identities.select(first.publicKey);

    expect(selected?.publicKey, first.publicKey);
    expect((await launch().restore())?.publicKey, first.publicKey);
  });

  test('an identity this device does not keep is not selected', () async {
    final first = _factory.createWithNewKeyPair();
    final identities = launch();
    await identities.add(first);

    final stranger = _factory.createWithNewKeyPair().publicKey;

    expect(await identities.select(stranger), isNull);
    expect((await launch().restore())?.publicKey, first.publicKey);
  });

  test('logging in again replaces the signer of an identity', () async {
    final key = _factory.createWithNewKeyPair();
    final identities = launch();
    await identities.add(Nip07Signer(publicKey: key.publicKey));
    await identities.add(key);

    final relaunched = launch();

    expect(await relaunched.restore(), isA<Bip340Signer>());
    expect(relaunched.pubkeys, [key.publicKey]);
  });

  test('removing the logged identity logs in one that is left', () async {
    final first = _factory.createWithNewKeyPair();
    final second = _factory.createWithNewKeyPair();
    final identities = launch();
    await identities.add(first);
    await identities.add(second);

    final next = await identities.remove(second.publicKey);

    expect(next?.publicKey, first.publicKey);
    final relaunched = launch();
    expect((await relaunched.restore())?.publicKey, first.publicKey);
    expect(relaunched.pubkeys, [first.publicKey]);
  });

  test('removing the last identity logs out', () async {
    final only = _factory.createWithNewKeyPair();
    final identities = launch();
    await identities.add(only);

    expect(await identities.remove(only.publicKey), isNull);
    expect(await launch().restore(), isNull);
  });

  test('the identity of an install from before is still logged in', () async {
    final signer = _factory.createWithNewKeyPair();
    FlutterSecureStorage.setMockInitialValues({
      'iolite_identity': jsonEncode(codec.encode(signer)),
    });

    final identities = launch();
    final restored = await identities.restore();

    expect(restored?.publicKey, signer.publicKey);
    expect(identities.pubkeys, [signer.publicKey]);
    expect(await _storage.read(key: 'iolite_identity'), isNull);
    expect((await launch().restore())?.publicKey, signer.publicKey);
  });
}
