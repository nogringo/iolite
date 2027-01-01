import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/blossom_uploads.dart';
import 'package:iolite/src/chat/wrap_keys.dart';
import 'package:iolite/src/config.dart';
import 'package:iolite/src/server_list_editor.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/open_local_store.dart';
import 'package:path/path.dart' as p;

import 'local_only.dart';
import 'trusting_relay.dart';

void main() {
  late Directory directory;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // tests are on Android unless told otherwise, without its notifications
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    HttpOverrides.global = LocalOnly();
    FlutterSecureStorage.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('iolite_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await directory.delete(recursive: true);
  });

  // The relay managers are left open: a session that just closed may still ask.
  Future<List<String>> traces(Services services, String pubkey) async => [
    for (final entry in directory.listSync())
      if (p.basename(entry.path).contains(pubkey)) entry.path,
    for (final MapEntry(:key, :value)
        in (await services.secureStorage.readAll()).entries)
      if (key.contains(pubkey) || value.contains(pubkey)) key,
    for (final queued in await services.queue.listAll())
      if (queued.account == pubkey) queued.id,
  ];

  Future<Iterable<String>> profilesKept() async {
    final store = await openLocalStore('iolite_profiles');
    final kept = await store.readAll(Tables.profiles);
    await store.close();
    return kept.keys;
  }

  test('an erased account leaves no trace, and the one kept opens', () async {
    final services = await Services.create();
    final kept = const Bip340SignerFactory().createWithNewKeyPair();
    await services.login(kept);
    await services.createIdentity();
    final erased = services.session.value!.pubkey;
    await services.session.value!.chat!.send({erased}, 'a note');
    services.profiles.show(
      Nip01Event(pubkey: erased, kind: 0, tags: const [], content: '{}'),
    );
    expect(await traces(services, erased), hasLength(greaterThan(3)));
    expect(await profilesKept(), [erased]);

    await services.eraseAccount();
    expect(await traces(services, erased), isEmpty);
    expect(await profilesKept(), isEmpty);
    expect(services.identities, [kept.publicKey]);
    expect(services.session.value!.pubkey, kept.publicKey);
    expect(await traces(services, kept.publicKey), isNotEmpty);

    await services.eraseAccount();
    expect(services.session.value, isNull);
    expect(await traces(services, kept.publicKey), isEmpty);
    await services.queue.dispose();
  });

  test('a new identity lists its file servers, and the next upload goes to '
      'those it changes them for', () async {
    final services = await Services.create();
    await services.createIdentity();
    final session = services.session.value!;
    Future<List<String>> used() => blossomServersFor(
      services.blossomServers,
      session.pubkey,
      fallback: ['none listed'],
    );
    expect(await used(), defaultBlossomServers);

    final editor = session.blossomServers!;
    await editor.save(
      current: await editor.read(),
      servers: ['https://files.example.com'],
    );
    expect(await used(), ['https://files.example.com']);
    await services.eraseAccount();
    await services.queue.dispose();
  });

  test('a new identity receives files on the server of iolite', () async {
    final services = await Services.create();
    await services.createIdentity();
    final list = await services.session.value!.inboxServers!.read();
    expect(inboxServersIn(list), [defaultInboxServer]);
    expect(defaultBlossomServers, isNot(contains(defaultInboxServer)));
    await services.eraseAccount();
    await services.queue.dispose();
  });

  test('a gift wrap authenticates as the key that signed it', () async {
    final relay = MockRelay(requireAuthForEvents: true);
    await relay.start();
    final services = await Services.create();
    await services.createIdentity();
    final session = services.session.value!;
    final key = const Bip340SignerFactory().createWithNewKeyPair();
    final wrap = await key.sign(
      Nip01Event(
        pubkey: key.publicKey,
        kind: 1059,
        tags: [
          ['p', session.pubkey],
        ],
        content: '',
      ),
    );
    await services.wrapKeys.publish(
      (event: wrap, key: key),
      relaySet: UrlSet.explicit([relay.url]),
      account: session.pubkey,
      openTo: const {},
    );
    await services.queue
        .watch(wrap.id, account: session.pubkey)
        .firstWhere((record) => record?.deliveredAt != null);
    final auth = relay.received('AUTH').single[1] as Map;
    expect(auth['pubkey'], key.publicKey);

    await services.eraseAccount();
    await services.queue.dispose();
    await relay.stop();
  });

  test(
    'a gift wrap authenticates as the identity where the user lets the relay '
    'know who writes',
    () async {
      final services = await Services.create();
      await services.createIdentity();
      final session = services.session.value!;
      final relay = MockRelay();
      takeWrapsFrom(relay, {session.pubkey});
      await relay.start();
      final key = const Bip340SignerFactory().createWithNewKeyPair();
      final wrap = await key.sign(
        Nip01Event(pubkey: key.publicKey, kind: 1059, tags: [], content: ''),
      );
      await services.wrapKeys.publish(
        (event: wrap, key: key),
        relaySet: UrlSet.explicit([relay.url]),
        account: session.pubkey,
        openTo: {relay.url},
      );
      final open = WrapKeys.openAccountOf(session.pubkey);
      await services.queue
          .watch(wrap.id, account: open)
          .firstWhere((record) => record?.deliveredAt != null);
      expect(relay.events.single.id, wrap.id);

      await services.eraseAccount();
      expect(await services.queue.get(wrap.id, account: open), isNull);
      await services.queue.dispose();
      await relay.stop();
    },
  );

  test('a push opens the chat of any identity kept, one at a time', () async {
    final services = await Services.create();
    await services.createIdentity();
    final first = services.session.value!.pubkey;
    await services.session.value!.chat!.send({first}, 'a note');
    await services.createIdentity();
    final second = services.session.value!.pubkey;

    Future<List<String>> notesOf(String pubkey) async {
      final notes = <String>[];
      expect(
        await services.withChat(pubkey, (chat) async {
          expect(chat.me, pubkey);
          for (final conversation in chat.conversations) {
            notes.addAll(chat.messagesOf(conversation).map((m) => m.content));
          }
        }),
        isTrue,
      );
      return notes;
    }

    expect(
      await Future.wait([notesOf(first), notesOf(second), notesOf(first)]),
      [
        ['a note'],
        <String>[],
        ['a note'],
      ],
    );
    expect(services.session.value!.pubkey, second);

    // the user comes back to it while a push has it open
    final pushed = notesOf(first);
    await services.switchTo(first);
    expect(await pushed, ['a note']);
    expect(await notesOf(first), ['a note']);
    expect(services.session.value!.chat!.conversations, hasLength(1));

    final stranger = const Bip340SignerFactory().createWithNewKeyPair();
    expect(
      await services.withChat(stranger.publicKey, (_) async => fail('no chat')),
      isFalse,
    );
    await services.eraseAccount();
    await services.eraseAccount();
    await services.queue.dispose();
  });

  test('the identity of the last launch opens once the app shows', () async {
    final services = await Services.create();
    final pubkey = const Bip340SignerFactory().createWithNewKeyPair();
    await services.login(pubkey);
    await services.logout();
    await services.createIdentity();
    final kept = services.session.value!.pubkey;
    await services.queue.dispose();
    await services.session.value!.close();

    final next = await Services.create();
    expect(next.identities, [kept]);
    expect(next.session.value, isNull);
    next.show();
    expect(next.session.value!.pubkey, kept);
    await next.eraseAccount();
    await next.queue.dispose();
  });
}
