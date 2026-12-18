import 'dart:async';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/event_cache.dart';
import 'package:iolite/src/relay_list_editor.dart';

const _factory = Bip340SignerFactory();
const _alice =
    'a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1';

Future<void> _until(FutureOr<bool> Function() condition) async {
  final waited = Stopwatch()..start();
  while (!await condition()) {
    if (waited.elapsed > const Duration(seconds: 15)) {
      fail('condition not met after 15 seconds');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  group('the tags of a rewritten relay list', () {
    Nip01Event listOf(List<List<String>> tags) =>
        Nip01Event(pubkey: _alice, kind: 10002, tags: tags, content: '');

    List<RelayUrl> relays(List<String> urls) =>
        urls.map(RelayUrl.parse).toList();

    test('a relay the list names keeps its marker, a new one has none', () {
      expect(
        editedRelayListTags(
          listOf([
            ['r', 'wss://both.test'],
            ['r', 'wss://write.test/', 'write'],
            ['r', 'wss://read.test', 'read'],
            ['r', 'wss://gone.test'],
          ]),
          relays([
            'wss://read.test',
            'wss://new.test',
            'wss://WRITE.test',
            'wss://both.test',
          ]),
        ),
        [
          ['r', 'wss://read.test', 'read'],
          ['r', 'wss://new.test'],
          ['r', 'wss://write.test/', 'write'],
          ['r', 'wss://both.test'],
        ],
      );
    });

    test('a relay given twice is named once', () {
      expect(
        editedRelayListTags(
          null,
          relays(['wss://one.test', 'wss://one.test/', 'wss://two.test']),
        ),
        [
          ['r', 'wss://one.test'],
          ['r', 'wss://two.test'],
        ],
      );
    });

    test('the tags that name no relay stay', () {
      expect(
        editedRelayListTags(
          listOf([
            ['client', 'other'],
            ['r', 'wss://one.test'],
          ]),
          relays(['wss://two.test']),
        ),
        [
          ['r', 'wss://two.test'],
          ['client', 'other'],
        ],
      );
    });

    test('a list left without a relay to write to loses its markers', () {
      expect(
        editedRelayListTags(
          listOf([
            ['r', 'wss://write.test'],
            ['r', 'wss://read.test', 'read'],
          ]),
          relays(['wss://read.test']),
        ),
        [
          ['r', 'wss://read.test'],
        ],
      );
    });
  });

  group('against relays', () {
    late MockRelay old, gained, indexer;
    late RelayManager relayManager;
    late PublishQueue queue;
    late NostrSigner alice;
    late Nip65Fetcher nip65;
    late RelayListEditor editor;

    Future<Nip01Event> signed(
      int kind, {
      List<List<String>> tags = const [],
      String content = '',
      int? createdAt,
    }) => alice.sign(
      Nip01Event(
        pubkey: alice.publicKey,
        kind: kind,
        tags: tags,
        content: content,
        createdAt: createdAt,
      ),
    );

    List<Nip01Event> held(MockRelay relay, int kind) =>
        relay.matchingEvents(Filter(authors: [alice.publicKey], kinds: [kind]));

    setUp(() async {
      alice = _factory.createWithNewKeyPair();
      old = MockRelay();
      gained = MockRelay();
      indexer = MockRelay();
      await old.start();
      await gained.start();
      final list = await signed(
        10002,
        tags: [
          ['r', old.url],
        ],
      );
      old.publish(list);
      await indexer.start(events: [list]);

      relayManager = RelayManager(
        nostrTransportFactory: webSocketTransportFactory(),
      );
      final reqs = RelayReqs(
        relayManager: relayManager,
        eventVerifier: Bip340EventVerifier(),
      );
      final cache = MemoryEventCache();
      final checks = MemoryLookupCheckStore();
      const timeout = Duration(seconds: 2);
      nip65 = Nip65Fetcher(
        reqs: reqs,
        relays: [indexer.url],
        timeout: timeout,
        cache: cache,
        checks: checks,
      );
      final dmRelays = DmRelaysFetcher(
        reqs: reqs,
        nip65Fetcher: nip65,
        relays: [indexer.url],
        timeout: timeout,
        cache: cache,
        checks: checks,
      );
      queue = PublishQueue.withDostr(
        relayManager,
        store: MemoryPublishQueueStore(),
        relayListFn: fetcherUrlListFn(
          nip65: nip65,
          dmRelays: dmRelays,
          blossomServers: BlossomServersFetcher(
            reqs: reqs,
            nip65Fetcher: nip65,
            relays: [indexer.url],
            timeout: timeout,
          ),
        ),
      )..start();
      editor = RelayListEditor(
        identity: alice,
        fetcher: Nip65Fetcher(
          reqs: reqs,
          relays: [indexer.url],
          timeout: timeout,
          cache: cache,
          maxAge: Duration.zero,
        ),
        queue: queue,
        hosted: [
          MetadataFetcher(
            reqs: reqs,
            nip65Fetcher: nip65,
            relays: [indexer.url],
            timeout: timeout,
            maxAge: Duration.zero,
          ),
          dmRelays,
        ],
        indexers: [indexer.url],
      );
    });

    tearDown(() async {
      await queue.dispose();
      await relayManager.dispose();
      await old.stop();
      await gained.stop();
      await indexer.stop();
    });

    test('an identity without a relay list gets one', () async {
      alice = _factory.createWithNewKeyPair();
      final other = RelayListEditor(
        identity: alice,
        fetcher: editor.fetcher,
        queue: queue,
        indexers: [indexer.url],
      );
      expect(await other.read(), isNull);

      final saved = await other.save(current: null, relays: [gained.url]);

      await _until(
        () => held(gained, 10002).isNotEmpty && held(indexer, 10002).isNotEmpty,
      );
      expect(held(gained, 10002).single.id, saved.id);
      expect(saved.tags, [
        ['r', gained.url],
      ]);
    });

    test('the new list goes to its relays, to the one it leaves and to the '
        'indexers', () async {
      final current = await editor.read();

      final saved = await editor.save(current: current, relays: [gained.url]);

      await _until(
        () => [
          old,
          gained,
          indexer,
        ].every((relay) => held(relay, 10002).singleOrNull?.id == saved.id),
      );
      expect(writeRelaysOf(saved), [gained.url]);
      expect(saved.createdAt, greaterThan(current!.createdAt));
    });

    test('what lives on the write relays follows the list to the relay it '
        'gains', () async {
      final profile = await signed(0, content: '{"name":"Alice"}');
      final dmList = await signed(
        10050,
        tags: [
          ['relay', old.url],
        ],
      );
      old
        ..publish(profile)
        ..publish(dmList);

      await editor.save(
        current: await editor.read(),
        relays: [old.url, gained.url],
      );

      await _until(
        () => held(gained, 0).isNotEmpty && held(gained, 10050).isNotEmpty,
      );
      expect(held(gained, 0).single.id, profile.id);
      expect(held(gained, 10050).single.id, dmList.id);
    });

    test('nothing follows a list that gains no relay to write to', () async {
      old.publish(await signed(0, content: '{"name":"Alice"}'));
      final current = await editor.read();
      final read = await signed(
        10002,
        tags: [
          ['r', old.url],
          ['r', gained.url, 'read'],
        ],
        createdAt: current!.createdAt + 1,
      );

      final saved = await editor.save(
        current: read,
        relays: [gained.url, old.url],
      );

      await _until(() => held(gained, 10002).singleOrNull?.id == saved.id);
      expect(saved.tags, [
        ['r', gained.url, 'read'],
        ['r', old.url],
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(held(gained, 0), isEmpty);
    });

    test('a list no relay gave is not rewritten', () async {
      alice = _factory.createWithNewKeyPair();
      final other = RelayListEditor(
        identity: alice,
        fetcher: editor.fetcher,
        queue: queue,
      );
      await indexer.stop();

      await expectLater(
        other.read(),
        throwsA(isA<RelayListNotReadException>()),
      );
    });

    test('what was saved is read at once, by the next edit and by what is '
        'published to the write relays', () async {
      expect(writeRelaysOf((await nip65.fetch(alice.publicKey))!), [old.url]);

      final saved = await editor.save(
        current: await editor.read(),
        relays: [gained.url],
      );
      await _until(() => held(gained, 10002).isNotEmpty);
      // a relay that still gives the list before this one
      await indexer.stop();
      await old.stop();

      expect((await editor.read())!.id, saved.id);
      final note = await signed(1, content: 'hello');
      await queue.publish(
        note,
        relaySet: UrlSet.outbox(alice.publicKey),
        account: alice.publicKey,
      );
      await _until(() => held(gained, 1).isNotEmpty);
    });
  });
}
