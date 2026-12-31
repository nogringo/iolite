import 'dart:async';
import 'dart:convert';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/kept_profiles.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

const _factory = Bip340SignerFactory();

void main() {
  late MockRelay indexer, theirs;
  late RelayManager relayManager;
  late RelayReqs reqs;
  late Profiles profiles;
  late Set<String> strangers;

  Profiles launch([KeptProfiles? kept]) => Profiles(
    MetadataFetcher(
      reqs: reqs,
      relays: [indexer.url],
      nip65Fetcher: Nip65Fetcher(reqs: reqs, relays: [indexer.url]),
    ),
    indexed: MetadataFetcher(reqs: reqs, relays: [indexer.url]),
    isStranger: (pubkey) => strangers.contains(pubkey),
    kept: kept,
  );

  setUp(() async {
    indexer = MockRelay();
    theirs = MockRelay();
    await indexer.start();
    await theirs.start();
    relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    reqs = RelayReqs(
      relayManager: relayManager,
      eventVerifier: Bip340EventVerifier(),
    );
    strangers = {};
    profiles = launch();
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

  test(
    'a profile shows as soon as a relay gives it, without the others',
    () async {
      final bob = await someone('Bob', on: indexer);
      theirs.answerRequests = false;
      final shown = Completer<String?>();
      profiles.addListener(() => shown.complete(profiles.known(bob)?.name));
      var isRead = false;
      final reading = profiles.of(bob).whenComplete(() => isRead = true);
      expect(await shown.future, 'Bob');
      expect(isRead, isFalse);
      expect((await reading)?.name, 'Bob');
    },
  );

  group('from one launch to the next', () {
    late LocalStore store;

    setUp(() => store = SqliteLocalStore.inMemory());
    tearDown(() => store.close());

    Future<Profiles> next() async => launch(await KeptProfiles.open(store));

    Future<Nip01Event> profileOf(
      NostrSigner signer,
      String name, {
      required int at,
    }) => signer.sign(
      Nip01Event(
        pubkey: signer.publicKey,
        kind: 0,
        tags: const [],
        content: '{"name":"$name"}',
        createdAt: at,
      ),
    );

    test('a profile is known before a relay answers, and only a newer one '
        'takes its place', () async {
      final signer = _factory.createWithNewKeyPair();
      final bob = signer.publicKey;
      indexer.publish(await profileOf(signer, 'Bob', at: 2000));
      expect((await (await next()).of(bob))?.name, 'Bob');

      final second = await next();
      expect(second.known(bob)?.name, 'Bob');
      second.show(await profileOf(signer, 'Robert', at: 3000));

      // the relay still has the first
      final third = await next();
      expect(third.known(bob)?.name, 'Robert');
      expect((await third.of(bob))?.name, 'Robert');

      indexer.publish(await profileOf(signer, 'Rob', at: 4000));
      expect((await (await next()).of(bob))?.name, 'Rob');
      expect((await next()).known(bob)?.name, 'Rob');
    });

    test('someone who no longer shows leaves after a month', () async {
      final signer = _factory.createWithNewKeyPair();
      final event = await profileOf(signer, 'Bob', at: 2000);
      Future<void> readAgo(Duration age) => store.write(Tables.profiles, {
        signer.publicKey: jsonEncode({
          'at': DateTime.now().subtract(age).millisecondsSinceEpoch,
          'event': event.toJson(),
        }),
      });
      await readAgo(const Duration(days: 29));
      expect((await next()).known(signer.publicKey)?.name, 'Bob');
      await readAgo(const Duration(days: 31));
      expect((await next()).known(signer.publicKey), isNull);
      expect(await store.readAll(Tables.profiles), isEmpty);
    });

    test(
      'nothing is kept once forgotten, a lookup under way included',
      () async {
        final bob = await someone('Bob', on: indexer);
        final carol = await someone('Carol', on: indexer);
        final profiles = await next();
        await profiles.of(bob);
        final reading = profiles.of(carol);
        await profiles.forget();
        await reading;
        expect(await store.readAll(Tables.profiles), isEmpty);

        expect((await profiles.of(bob))?.name, 'Bob');
        expect(await store.readAll(Tables.profiles), {bob: anything});
      },
    );
  });
}
