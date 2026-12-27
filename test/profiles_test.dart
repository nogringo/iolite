import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/profiles.dart';

const _factory = Bip340SignerFactory();

void main() {
  late MockRelay indexer, theirs;
  late RelayManager relayManager;
  late Profiles profiles;
  late Set<String> strangers;

  setUp(() async {
    indexer = MockRelay();
    theirs = MockRelay();
    await indexer.start();
    await theirs.start();
    relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    final reqs = RelayReqs(
      relayManager: relayManager,
      eventVerifier: Bip340EventVerifier(),
    );
    strangers = {};
    profiles = Profiles(
      MetadataFetcher(
        reqs: reqs,
        relays: [indexer.url],
        nip65Fetcher: Nip65Fetcher(reqs: reqs, relays: [indexer.url]),
      ),
      indexed: MetadataFetcher(reqs: reqs, relays: [indexer.url]),
      isStranger: (pubkey) => strangers.contains(pubkey),
    );
  });

  tearDown(() async {
    await relayManager.dispose();
    await indexer.stop();
    await theirs.stop();
  });

  /// Someone whose relay list names [theirs], and whose name is on [on].
  Future<String> someone(String name, {required MockRelay on}) async {
    final signer = _factory.createWithNewKeyPair();
    Future<Nip01Event> signed(
      int kind,
      String content,
      List<List<String>> tags,
    ) => signer.sign(
      Nip01Event(
        pubkey: signer.publicKey,
        kind: kind,
        tags: tags,
        content: content,
      ),
    );
    indexer.publish(
      await signed(10002, '', [
        ['r', theirs.url],
      ]),
    );
    on.publish(await signed(0, '{"name":"$name"}', const []));
    return signer.publicKey;
  }

  test('what a search gave shows until the profile is read', () async {
    final bob = await someone('Bob', on: theirs);
    final carol = _factory.createWithNewKeyPair().publicKey;
    profiles
      ..showMeanwhile(bob, const Profile(name: 'Bobby'))
      ..showMeanwhile(carol, const Profile(name: 'Carol'));
    expect(profiles.known(bob)?.name, 'Bobby');
    expect((await profiles.of(bob))?.name, 'Bob');
    expect((await profiles.of(carol))?.name, 'Carol');

    profiles.showMeanwhile(bob, const Profile(name: 'Bobby'));
    expect(profiles.known(bob)?.name, 'Bob');
  });

  test('many are read at once on the indexers alone, until one is asked for '
      'by itself', () async {
    final bob = await someone('Bobby', on: indexer);
    final carol = await someone('Carol', on: indexer);
    final dave = await someone('Dave', on: theirs);
    var told = 0;
    profiles.addListener(() => told++);
    await profiles.readMeanwhile([bob, carol, dave]);
    expect(profiles.known(bob)?.name, 'Bobby');
    expect(profiles.known(carol)?.name, 'Carol');
    expect(profiles.known(dave), isNull);
    expect(theirs.clients, isEmpty);
    expect(told, 1);

    expect((await profiles.of(dave))?.name, 'Dave');
    expect(theirs.clients, isNotEmpty);
    await profiles.readMeanwhile([bob, carol, dave]);
    expect(profiles.known(dave)?.name, 'Dave');
  });

  test('a stranger is looked for on the indexers alone', () async {
    final bob = await someone('Bob', on: indexer);
    final carol = await someone('Carol', on: theirs);
    strangers.addAll([bob, carol]);
    expect((await profiles.of(bob))?.name, 'Bob');
    expect(await profiles.of(carol), isNull);
    expect(theirs.clients, isEmpty);

    // no more one, once accepted
    strangers.remove(carol);
    expect((await profiles.of(carol))?.name, 'Carol');
    expect(theirs.clients, isNotEmpty);
  });
}
