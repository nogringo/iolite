import 'dart:convert';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/identity_creation.dart';

const _factory = Bip340SignerFactory();

void main() {
  late MockRelay relay, indexer;
  late RelayManager relayManager;
  late RelayPublishes publishes;
  late NostrSigner signer;

  setUp(() async {
    relay = MockRelay();
    indexer = MockRelay();
    await relay.start();
    await indexer.start();
    relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    publishes = RelayPublishes(relayManager: relayManager);
    signer = _factory.createWithNewKeyPair();
  });

  tearDown(() async {
    await relayManager.dispose();
    await relay.stop();
    await indexer.stop();
  });

  List<int> kindsOn(MockRelay relay) => [
    for (final event in relay.matchingEvents(
      Filter(authors: [signer.publicKey]),
    ))
      event.kind,
  ]..sort();

  test(
    'a new identity is announced on its relays and on the indexers',
    () async {
      await publishNewIdentity(
        signer: signer,
        name: 'Alice',
        relays: [relay.url],
        publishes: publishes,
        indexers: [indexer.url],
      );

      expect(kindsOn(relay), [0, 10002, 10050]);
      // where it receives messages is read from its write relays, not indexed
      expect(kindsOn(indexer), [0, 10002]);

      final profile = relay
          .matchingEvents(Filter(authors: [signer.publicKey], kinds: [0]))
          .single;
      expect(jsonDecode(profile.content), {'name': 'Alice'});
    },
  );

  test('the lists it publishes are the ones its readers look for', () async {
    await publishNewIdentity(
      signer: signer,
      name: '',
      relays: [relay.url],
      publishes: publishes,
      indexers: [indexer.url],
    );
    expect(kindsOn(relay), [10002, 10050]);

    final reqs = RelayReqs(
      relayManager: relayManager,
      eventVerifier: Bip340EventVerifier(),
    );
    final nip65 = Nip65Fetcher(reqs: reqs, relays: [indexer.url]);
    final relayList = await nip65.fetch(signer.publicKey);
    expect(writeRelaysOf(relayList!), [relay.url]);

    final dmRelays = await DmRelaysFetcher(
      reqs: reqs,
      nip65Fetcher: nip65,
      relays: [indexer.url],
    ).fetch(signer.publicKey);
    expect(dmRelaysOf(dmRelays!), [relay.url]);
  });

  test('it fails when none of its relays takes the lists', () async {
    relay.rejectEventsWith = 'blocked: not on the list';

    await expectLater(
      publishNewIdentity(
        signer: signer,
        name: 'Alice',
        relays: [relay.url],
        publishes: publishes,
        indexers: [indexer.url],
      ),
      throwsA(
        isA<IdentityNotPublishedException>().having(
          (e) => e.message,
          'message',
          contains('blocked: not on the list'),
        ),
      ),
    );
  });

  test('it fails when its relay cannot be reached', () async {
    await relay.stop();

    await expectLater(
      publishNewIdentity(
        signer: signer,
        name: 'Alice',
        relays: [relay.url],
        publishes: publishes,
        indexers: [indexer.url],
        timeout: const Duration(seconds: 2),
      ),
      throwsA(isA<IdentityNotPublishedException>()),
    );
  });

  test('it refuses relays that are not addresses', () {
    expect(
      publishNewIdentity(
        signer: signer,
        name: 'Alice',
        relays: ['not a relay'],
        publishes: publishes,
        indexers: [indexer.url],
      ),
      throwsFormatException,
    );
  });
}
