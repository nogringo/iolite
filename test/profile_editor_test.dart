import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/profile_editor.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/storage/asked_files.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

import 'fake_blossom.dart';

const _factory = Bip340SignerFactory();
const _serverOne = 'https://one.blossom.test';
const _serverTwo = 'https://two.blossom.test';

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
  group('the content of a rewritten profile', () {
    Map<String, Object?> edited(
      Object? fields, {
      required String name,
      String? picture,
      bool removePicture = false,
    }) => jsonDecode(
      editedProfileContent(
        fields == null ? null : jsonEncode(fields),
        name: name,
        picture: picture,
        removePicture: removePicture,
      ),
    ) as Map<String, Object?>;

    test('keeps the fields iolite does not show', () {
      expect(
        edited(
          {
            'name': 'alice',
            'about': 'hello',
            'nip05': 'alice@example.com',
            'picture': 'https://example.com/a.png',
            'bot': false,
          },
          name: 'Alice',
          picture: 'https://example.com/b.png',
        ),
        {
          'name': 'Alice',
          'about': 'hello',
          'nip05': 'alice@example.com',
          'picture': 'https://example.com/b.png',
          'bot': false,
        },
      );
    });

    test('writes the name where it is read from', () {
      expect(
        edited({'name': 'alice', 'display_name': 'Alice A.'}, name: 'Alice B.'),
        {'name': 'alice', 'display_name': 'Alice B.'},
      );
      expect(edited({'name': 'alice', 'display_name': ' '}, name: 'Alice'), {
        'name': 'Alice',
        'display_name': ' ',
      });
    });

    test('an empty name leaves none', () {
      expect(
        edited({
          'name': 'alice',
          'display_name': 'Alice',
          'about': 'hello',
        }, name: ''),
        {'about': 'hello'},
      );
    });

    test('the picture stays unless it is replaced or removed', () {
      const fields = {'name': 'alice', 'picture': 'http://example.com/a.png'};
      expect(edited(fields, name: 'alice'), fields);
      expect(edited(fields, name: 'alice', removePicture: true), {
        'name': 'alice',
      });
    });

    test('a content that is not an object is rewritten', () {
      expect(editedProfileContent(null, name: 'Alice'), '{"name":"Alice"}');
      expect(editedProfileContent('[]', name: 'Alice'), '{"name":"Alice"}');
      expect(editedProfileContent('{', name: ''), '{}');
    });
  });

  group('against a relay', () {
    late MockRelay relay, indexer;
    late FakeBlossom blossom;
    late RelayManager relayManager;
    late PublishQueue queue;
    late NostrSigner alice;
    late Profiles profiles;
    late ProfileEditor editor;
    final picture = Uint8List.fromList(List.generate(900, (i) => i % 251));

    List<Nip01Event> profilesOn(MockRelay relay) =>
        relay.matchingEvents(Filter(authors: [alice.publicKey], kinds: [0]));

    setUp(() async {
      alice = _factory.createWithNewKeyPair();
      blossom = FakeBlossom([_serverOne, _serverTwo]);
      relay = MockRelay();
      indexer = MockRelay();
      await indexer.start();
      await relay.start(
        events: [
          await alice.sign(
            Nip01Event(
              pubkey: alice.publicKey,
              kind: 10002,
              tags: [
                ['r', relay.url],
              ],
              content: '',
            ),
          ),
        ],
      );
      relayManager = RelayManager(
        nostrTransportFactory: webSocketTransportFactory(),
      );
      final reqs = RelayReqs(
        relayManager: relayManager,
        eventVerifier: Bip340EventVerifier(),
      );
      final nip65 = Nip65Fetcher(reqs: reqs, relays: [relay.url]);
      final dmRelays = DmRelaysFetcher(
        reqs: reqs,
        nip65Fetcher: nip65,
        relays: [relay.url],
      );
      final blossomServers = BlossomServersFetcher(
        reqs: reqs,
        nip65Fetcher: nip65,
        relays: [relay.url],
      );
      queue = PublishQueue.withDostr(
        relayManager,
        store: MemoryPublishQueueStore(),
        relayListFn: fetcherUrlListFn(
          nip65: nip65,
          dmRelays: dmRelays,
          blossomServers: blossomServers,
        ),
      )..start();
      MetadataFetcher fetcher(Duration maxAge) => MetadataFetcher(
        reqs: reqs,
        nip65Fetcher: nip65,
        relays: [relay.url],
        timeout: const Duration(seconds: 2),
        maxAge: maxAge,
      );
      profiles = Profiles(fetcher(const Duration(minutes: 10)));
      editor = ProfileEditor(
        identity: alice,
        fetcher: fetcher(Duration.zero),
        queue: queue,
        blossom: Blossom(httpClient: blossom.client),
        blossomServers: blossomServers,
        profiles: profiles,
        asked: AskedFiles(SqliteLocalStore.inMemory()),
        defaultFileServers: const [_serverOne, _serverTwo],
        indexers: [indexer.url],
      );
    });

    tearDown(() async {
      await queue.dispose();
      await relayManager.dispose();
      await relay.stop();
      await indexer.stop();
    });

    test('an identity without a profile gets one', () async {
      expect(await editor.read(), isNull);

      await editor.save(current: null, name: 'Alice');

      await _until(
        () => profilesOn(relay).isNotEmpty && profilesOn(indexer).isNotEmpty,
      );
      expect(profilesOn(relay).single.content, '{"name":"Alice"}');
      expect(profilesOn(indexer).single.id, profilesOn(relay).single.id);
      expect(blossom.requests, isEmpty);
    });

    test(
      'a profile is rewritten with what it said, its tags and a later date',
      () async {
        final later = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 600;
        relay.publish(
          await alice.sign(
            Nip01Event(
              pubkey: alice.publicKey,
              kind: 0,
              tags: [
                ['i', 'github:alice', 'proof'],
              ],
              content: jsonEncode({'name': 'alice', 'about': 'hello'}),
              createdAt: later,
            ),
          ),
        );
        final current = await editor.read();
        expect(current!.createdAt, later);

        await editor.save(current: current, name: 'Alice');

        await _until(() => profilesOn(relay).single.id != current.id);
        final saved = profilesOn(relay).single;
        expect(jsonDecode(saved.content), {'name': 'Alice', 'about': 'hello'});
        expect(saved.tags, [
          ['i', 'github:alice', 'proof'],
        ]);
        expect(saved.createdAt, later + 1);
      },
    );

    test('the identity uploads its picture, which is public', () async {
      await editor.save(current: null, name: 'Alice', picture: picture);

      final hash = sha256.convert(picture).toString();
      expect(blossom.blobs[_serverOne]![hash], picture);
      expect(blossom.blobs[_serverTwo]![hash], picture);
      expect(blossom.uploaders[hash], alice.publicKey);
      await _until(() => profilesOn(relay).isNotEmpty);
      expect(jsonDecode(profilesOn(relay).single.content), {
        'name': 'Alice',
        'picture': '$_serverOne/$hash',
      });
    });

    test('nothing is published when no server takes the picture', () async {
      blossom.refusing.addAll([_serverOne, _serverTwo]);

      await expectLater(
        editor.save(current: null, name: 'Alice', picture: picture),
        throwsA(
          isA<PictureNotUploadedException>().having(
            (e) => e.details,
            'details',
            contains('not on the list'),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(profilesOn(relay), isEmpty);
      expect(profiles.known(alice.publicKey), isNull);
    });

    test('a profile no relay gave is not rewritten', () async {
      await relay.stop();

      await expectLater(editor.read(), throwsA(isA<ProfileNotReadException>()));
    });

    test('what was saved shows at once, and is what the next edit '
        'starts from', () async {
      var heard = 0;
      profiles.addListener(() => heard++);
      expect(await profiles.of(alice.publicKey), isNull);

      await editor.save(current: null, name: 'Alice');
      expect(heard, 1);
      expect(profiles.known(alice.publicKey)!.name, 'Alice');
      expect((await profiles.of(alice.publicKey))!.name, 'Alice');

      await relay.stop();
      final current = await editor.read();
      expect(current!.content, '{"name":"Alice"}');
    });
  });
}
