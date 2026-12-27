import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/people_search.dart';

void main() {
  late MockRelay relay;
  late RelayManager relayManager;
  late PeopleSearch search;

  setUp(() async {
    relay = MockRelay();
    await relay.start();
    relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    search = PeopleSearch(
      reqs: RelayReqs(
        relayManager: relayManager,
        eventVerifier: Bip340EventVerifier(),
      ),
      relay: RelayUrl.parse(relay.url),
      timeout: const Duration(milliseconds: 500),
    );
  });

  tearDown(() async {
    await relayManager.dispose();
    await relay.stop();
  });

  test('gives the people with the profile that names them', () async {
    final signer = const Bip340SignerFactory().createWithNewKeyPair();
    relay.publish(
      await signer.sign(
        Nip01Event(
          pubkey: signer.publicKey,
          kind: 0,
          tags: const [],
          content: '{"name":"russ","nip05":"russ@example.com"}',
        ),
      ),
    );
    final [person] = (await search.find('russ'))!;
    expect(person.pubkey, signer.publicKey);
    expect(person.profile.name, 'russ');
    expect(person.profile.address, 'russ@example.com');
  });

  test('tells nobody found from no answer', () async {
    expect(await search.find('russ'), isEmpty);
    relay.answerRequests = false;
    expect(await search.find('russ'), isNull);
    relay
      ..answerRequests = true
      ..closeRequestsWith = 'error: not now';
    expect(await search.find('russ'), isNull);
  });
}
