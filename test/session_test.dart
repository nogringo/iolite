import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip11/dostr_nip11.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/file_servers.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/chat/scheduled.dart';
import 'package:iolite/src/chat/scheduler_client.dart';
import 'package:iolite/src/chat/wrap_keys.dart';
import 'package:iolite/src/config.dart';
import 'package:iolite/src/data_keys/data_events.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';
import 'package:iolite/src/data_keys/data_relay_lists.dart';
import 'package:iolite/src/deletions.dart';
import 'package:iolite/src/event_cache.dart';
import 'package:iolite/src/private_relays.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/relay_list_editor.dart';
import 'package:iolite/src/self_list.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/signers/signer_codec.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';
import 'package:iolite/src/vanish.dart';

import 'fake_blossom.dart';
import 'local_chat.dart';
import 'local_files.dart';
import 'local_only.dart';
import 'moody_signer.dart';
import 'quick_delays.dart';

const _factory = Bip340SignerFactory();
const _fileServer = 'https://files.test';

class _Services implements Services {
  @override
  final RelayManager relayManager = RelayManager(
    nostrTransportFactory: webSocketTransportFactory(),
  );
  @override
  late final RelayReqs reqs = RelayReqs(
    relayManager: relayManager,
    eventVerifier: Bip340EventVerifier(),
  );
  @override
  late final RelayPublishes publishes = RelayPublishes(
    relayManager: relayManager,
  );
  @override
  final signerFactory = _factory;
  @override
  final lists = MemoryEventCache();
  @override
  late final Nip65Fetcher nip65;
  @override
  late final DmRelaysFetcher dmRelays = DmRelaysFetcher(
    reqs: reqs,
    nip65Fetcher: nip65,
    relays: [relay],
  );
  @override
  late final BlossomServersFetcher blossomServers = BlossomServersFetcher(
    reqs: reqs,
    nip65Fetcher: nip65,
    relays: [relay],
  );
  @override
  late final OutboxFetcher inboxServers = OutboxFetcher(
    reqs: reqs,
    kind: kInboxServersKind,
    nip65Fetcher: nip65,
    relays: [relay],
  );
  @override
  late final Blossom blossom = Blossom(httpClient: files.client);
  final files = FakeBlossom([_fileServer]);
  @override
  final Profiles profiles = Profiles(NoProfile());
  @override
  final FakeRelayInfo relayInfo = FakeRelayInfo({});
  @override
  final secureStorage = const FlutterSecureStorage();
  @override
  late final codec = SignerCodec(
    relayReqs: reqs,
    relayPublishes: RelayPublishes(relayManager: relayManager),
    signerFactory: _factory,
    bunkerAuthCallback: (_) {},
  );
  @override
  final GiftWrap giftWrap = GiftWrap(
    signer: () => null,
    eventVerifier: Bip340EventVerifier(),
    signerFactory: _factory,
  );
  @override
  late final PublishQueue queue = PublishQueue.withDostr(
    relayManager,
    store: MemoryPublishQueueStore(),
    publishTimeout: quickPublish,
    relayListFn: fetcherUrlListFn(
      nip65: nip65,
      dmRelays: dmRelays,
      blossomServers: blossomServers,
    ),
  )..start();
  @override
  late final WrapKeys wrapKeys = WrapKeys(
    store: SqliteLocalStore.inMemory(),
    queue: queue,
    relayManager: relayManager,
    signerFactory: _factory,
  );

  final RelayUrl relay;

  _Services(this.relay) {
    nip65 = Nip65Fetcher(reqs: reqs, relays: [relay]);
  }

  /// The relay manager stays: a chat that is still starting asks it for relays.
  Future<void> close() => queue.dispose();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Closed by the test, after the sessions that share it.
class _Kept extends ForwardingStore {
  _Kept() : super(SqliteLocalStore.inMemory());

  @override
  Future<void> close() async {}
}

Future<void> _until(FutureOr<bool> Function() condition) async {
  final waited = Stopwatch()..start();
  while (!await condition()) {
    if (waited.elapsed > const Duration(seconds: 20)) {
      fail('condition not met after 20 seconds');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  late MockRelay relay, data, other;

  /// Where the relay lists of the data keys are, apart from the identity.
  late MockRelay home;
  late NostrSigner alice, aliceData;
  late _Kept store;
  final opened = <(Session, _Services)>[];
  final deletedStores = <String>[];

  /// Alice as someone who pasted her nsec. By default, she has a signer.
  NostrSigner nsecOfAlice() =>
      _factory.create((alice as Bip340Signer).privateKey!);

  Future<Session> open({
    NostrSigner? identity,
    List<NostrSigner> dataKeys = const [],
    bool isNew = false,
    List<RelayUrl> fallbacks = const [],
    List<RelayUrl>? homes,
    List<RelayUrl>? offered,
  }) async {
    final services = _Services(relay.url);
    final session = Session(
      services,
      identity ?? MoodySigner(nsecOfAlice()),
      openStore: (_) async => store,
      deleteStore: (name) async => deletedStores.add(name),
      delays: quickDelays,
      indexers: [relay.url],
      fallbacks: fallbacks,
      dataKeyHomes: homes ?? [home.url],
      offeredDataRelays: offered,
    );
    opened.add((session, services));
    await session.open(dataKeys: dataKeys, isNew: isNew);
    return session;
  }

  Future<void> closeLast() async {
    final (session, services) = opened.removeLast();
    await session.close();
    await services.close();
  }

  /// A kind 10013 of Alice, where iolite kept her data before.
  Future<Nip01Event> privateRelays(List<RelayUrl> relays) async => alice.sign(
    Nip01Event(
      pubkey: alice.publicKey,
      kind: kPrivateRelaysKind,
      tags: const [],
      content: await alice.encryptNip44(
        plaintext: jsonEncode([
          for (final relay in relays) ['relay', relay],
        ]),
        recipientPubkey: alice.publicKey,
      ),
    ),
  );

  /// The relay list of a data key, as another device writes it.
  Future<Nip01Event> relaysOf(
    NostrSigner dataKey,
    List<RelayUrl> relays, {
    List<List<String>> besides = const [],
    int? createdAt,
  }) => dataKey.sign(
    Nip01Event(
      pubkey: dataKey.publicKey,
      kind: kRelayListKind,
      tags: [
        for (final relay in relays) ['r', relay],
        ...besides,
      ],
      content: '',
      createdAt: createdAt,
    ),
  );

  /// The data key list of Alice, as another device writes it.
  Future<Nip01Event> keyList(String dataPubkey, {int? createdAt}) async =>
      alice.sign(
        Nip01Event(
          pubkey: alice.publicKey,
          kind: kDataKeyListKind,
          tags: const [],
          content: await alice.encryptNip44(
            plaintext: DataKeyList(
              keys: [DataKey(pubkey: dataPubkey, scope: kDmScope)],
            ).toJsonString(),
            recipientPubkey: alice.publicKey,
          ),
          createdAt: createdAt,
        ),
      );

  List<Nip01Event> keyListsOn(MockRelay relay) => relay.matchingEvents(
    Filter(kinds: [kDataKeyListKind], authors: [alice.publicKey]),
  );

  Nip01Event? listOf(NostrSigner dataKey, {MockRelay? on}) => (on ?? home)
      .matchingEvents(
        Filter(kinds: [kRelayListKind], authors: [dataKey.publicKey]),
      )
      .firstOrNull;

  /// What the list of [dataKey] says at its home.
  List<List<String>>? published(NostrSigner dataKey) => listOf(dataKey)?.tags;

  List<List<String>> naming(List<String> relays) => [
    for (final relay in relays) ['r', relay],
  ];

  Future<Object?> contentOf(Nip01Event event) async => jsonDecode(
    await alice.decryptNip44(
      ciphertext: event.content,
      senderPubkey: alice.publicKey,
    ),
  );

  List<Nip01Event> dataOn(MockRelay relay) => relay.matchingEvents(
    Filter(
      kinds: [kDataRecordKind, kDataStateKind],
      authors: [aliceData.publicKey],
    ),
  );

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = LocalOnly();
    FlutterSecureStorage.setMockInitialValues({});
    store = _Kept();
    deletedStores.clear();
    alice = _factory.createWithNewKeyPair();
    aliceData = _factory.createWithNewKeyPair();
    relay = MockRelay();
    data = MockRelay();
    other = MockRelay();
    home = MockRelay();
    await relay.start(
      events: [
        for (final (kind, name) in [(10002, 'r'), (10050, 'relay')])
          await alice.sign(
            Nip01Event(
              pubkey: alice.publicKey,
              kind: kind,
              tags: [
                [name, relay.url],
              ],
              content: '',
            ),
          ),
      ],
    );
    await data.start();
    await other.start();
    await home.start();
  });

  tearDown(() async {
    while (opened.isNotEmpty) {
      await closeLast();
    }
    await store.store.close();
    for (final relay in [relay, data, other, home]) {
      await relay.stop();
    }
  });

  test('a new identity is ready before any relay answers', () async {
    await relay.stop();
    final session = await open(dataKeys: [aliceData], isNew: true);
    expect(session.status, SessionStatus.ready);
    expect(session.chat!.canWrite, isTrue);
    expect(session.chat!.dataRelays, recommendedDataRelays);
    await session.refresh();
    expect(session.status, SessionStatus.ready);
  });

  test('a new identity publishes its lists, its data key where it keeps its '
      'data, and its backup opens it elsewhere', () async {
    await open(dataKeys: [aliceData], isNew: true);
    await _until(
      () => listOf(aliceData) != null && keyListsOn(relay).isNotEmpty,
    );
    expect(published(aliceData), naming(recommendedDataRelays));
    expect(await contentOf(keyListsOn(relay).single), [
      ['key', aliceData.publicKey, kDmScope],
    ]);
    await closeLast();

    // neither place has something of both keys
    expect({
      for (final event in relay.events) event.pubkey,
    }, isNot(contains(aliceData.publicKey)));
    expect(
      {for (final event in home.events) event.pubkey},
      {aliceData.publicKey},
    );
    expect(
      listOf(aliceData)!.createdAt,
      lessThan(keyListsOn(relay).single.createdAt),
    );

    await store.store.close();
    store = _Kept();
    FlutterSecureStorage.setMockInitialValues({});
    final elsewhere = await open(
      dataKeys: [_factory.create((aliceData as Bip340Signer).privateKey!)],
    );
    await _until(() => elsewhere.status == SessionStatus.ready);
    expect(elsewhere.chat!.canWrite, isTrue);
    expect(elsewhere.chat!.dataRelays, recommendedDataRelays);
    expect(elsewhere.backupDue, isFalse);
  });

  test('a new identity is to be backed up until the user did', () async {
    final made = await open(
      identity: nsecOfAlice(),
      dataKeys: [aliceData],
      isNew: true,
    );
    expect(made.backupDue, isTrue);
    expect(made.identityBackupDue, isTrue);
    await closeLast();

    final again = await open(identity: nsecOfAlice());
    expect(again.identityBackupDue, isTrue);
    await again.backupSaved();
    expect(again.backupDue, isFalse);
    expect(again.identityBackupDue, isFalse);
    await closeLast();

    expect((await open()).backupDue, isFalse);
  });

  test('a name declined once is not offered again', () async {
    final session = await open(dataKeys: [aliceData], isNew: true);
    expect(session.nameDeclined, isFalse);
    await session.declineName();
    expect(session.nameDeclined, isTrue);
    await closeLast();

    expect((await open()).nameDeclined, isTrue);
  });

  group('a pasted nsec without a data key', () {
    test(
      'opens iolite with a new one, which alone is to be backed up',
      () async {
        final statuses = <SessionStatus>{};
        final session = await open(identity: nsecOfAlice());
        session.addListener(() => statuses.add(session.status));
        await _until(() => session.status == SessionStatus.ready);
        expect(statuses, isNot(contains(SessionStatus.needsDataKey)));
        expect(statuses, isNot(contains(SessionStatus.needsDataRelays)));
        expect(session.chat!.canWrite, isTrue);
        expect(session.chat!.dataRelays, recommendedDataRelays);
        await _until(() => session.backupDue);
        expect(session.identityBackupDue, isFalse);

        await _until(() => keyListsOn(relay).isNotEmpty);
        expect(await contentOf(keyListsOn(relay).single), [
          ['key', session.dataSigners!.all.single.publicKey, kDmScope],
        ]);
        await closeLast();

        final again = await open(identity: nsecOfAlice());
        expect(again.backupDue, isTrue);
        expect(again.identityBackupDue, isFalse);
      },
    );

    test('takes the one of its backup, which is saved already', () async {
      final session = await open(
        identity: nsecOfAlice(),
        dataKeys: [aliceData],
      );
      await _until(() => session.status == SessionStatus.ready);
      expect(session.list.keys.single.pubkey, aliceData.publicKey);
      expect(session.chat!.canWrite, isTrue);
      expect(session.backupDue, isFalse);
    });

    test('is asked first while one of its relays is silent, and keeps the '
        'list that relay holds', () async {
      final gone = MockRelay();
      relay.publish(
        await alice.sign(
          Nip01Event(
            pubkey: alice.publicKey,
            kind: 10002,
            tags: [
              ['r', relay.url],
              ['r', gone.url],
            ],
            content: '',
            createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 5,
          ),
        ),
      );
      final session = await open(identity: nsecOfAlice());
      await _until(() => session.status == SessionStatus.needsDataKey);
      expect(session.silentRelays, [gone.url]);
      expect(session.dataSigners!.all, isEmpty);
      expect(keyListsOn(relay), isEmpty);

      final before = await keyList(aliceData.publicKey);
      await gone.start(events: [before]);
      addTearDown(gone.stop);
      await _until(() async {
        await session.refresh();
        return session.silentRelays.isEmpty;
      });
      expect(session.list.keys.single.pubkey, aliceData.publicKey);
      expect(session.chat!.canWrite, isFalse);
      expect(session.dataSigners!.all, isEmpty);
      expect(keyListsOn(gone).single.id, before.id);
    });

    test('may go on without the relays that stay silent', () async {
      final gone = MockRelay();
      relay.publish(
        await alice.sign(
          Nip01Event(
            pubkey: alice.publicKey,
            kind: 10002,
            tags: [
              ['r', relay.url],
              ['r', gone.url],
            ],
            content: '',
            createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 5,
          ),
        ),
      );
      final session = await open(identity: nsecOfAlice());
      await _until(() => session.status == SessionStatus.needsDataKey);
      await session.setUp();
      expect(session.status, SessionStatus.ready);
      expect(session.chat!.canWrite, isTrue);
      expect(session.backupDue, isTrue);
    });
  });

  group('an identity that never said where it receives messages', () {
    List<Nip01Event> messageRelaysOn(MockRelay relay) => relay.matchingEvents(
      Filter(kinds: [10050], authors: [alice.publicKey]),
    );

    Future<Nip01Event> listOfAlice(int kind, List<List<String>> tags) =>
        alice.sign(
          Nip01Event(
            pubkey: alice.publicKey,
            kind: kind,
            tags: tags,
            content: '',
            createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 5,
          ),
        );

    setUp(() => relay.events.removeWhere((event) => event.kind == 10050));

    test('receives them as soon as its nsec is pasted, and is not told that '
        'nobody can write to it', () async {
      final session = await open(identity: nsecOfAlice());
      await _until(() => session.chat != null);
      final chat = session.chat!;
      var isTold = false;
      chat.addListener(() => isTold |= !chat.hasDmRelays);

      await _until(() => messageRelaysOn(relay).isNotEmpty);
      expect(messageRelaysOn(relay).single.tags, [
        for (final relay in defaultMessageRelays) ['relay', relay],
      ]);
      expect(chat.identityRelays, defaultMessageRelays);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(isTold, isFalse);
    });

    test('has the list sent where senders look when it has no relay list '
        'either', () async {
      relay.events.clear();
      await open(identity: nsecOfAlice());
      await _until(() => messageRelaysOn(relay).isNotEmpty);
    });

    test(
      'signs it once with the setup, when a signer has to approve',
      () async {
        final signer = MoodySigner(nsecOfAlice());
        final session = await open(identity: signer);
        await _until(() => session.status == SessionStatus.needsDataKey);
        expect(signer.asked, 0);

        await session.setUp();
        await _until(() => messageRelaysOn(relay).isNotEmpty);
        expect(
          signer.signed.where((event) => event.kind == 10050),
          hasLength(1),
        );
        expect(session.chat!.hasDmRelays, isTrue);
      },
    );

    test('is offered it when the setup is behind, and its signer asked for '
        'nothing', () async {
      relay.publish(await keyList(aliceData.publicKey));
      final signer = MoodySigner(nsecOfAlice());
      final session = await open(identity: signer, dataKeys: [aliceData]);
      await _until(() => session.chat?.hasDmRelays == false);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(signer.signed.where((event) => event.kind == 10050), isEmpty);

      await session.chat!.receiveMessagesOn([relay.url]);
      expect(session.chat!.hasDmRelays, isTrue);
      await _until(() => messageRelaysOn(relay).isNotEmpty);
    });

    test('is asked first while one of its relays is silent, and keeps the '
        'list that relay holds', () async {
      final gone = MockRelay();
      relay
        ..publish(
          await listOfAlice(10002, [
            ['r', relay.url],
            ['r', gone.url],
          ]),
        )
        ..publish(await keyList(aliceData.publicKey));
      final session = await open(
        identity: nsecOfAlice(),
        dataKeys: [aliceData],
      );
      await _until(() => session.chat?.hasDmRelays == false);
      expect(messageRelaysOn(relay), isEmpty);

      final chosen = await listOfAlice(10050, [
        ['relay', other.url],
      ]);
      await gone.start(events: [chosen]);
      addTearDown(gone.stop);
      await _until(() async {
        await session.services.relayManager.reconnectClosedConnections();
        return (await session.services.relayManager.connectRelay(gone.url))
            .connected;
      });
      await session.chat!.receiveMessagesOn(defaultMessageRelays);
      expect(session.chat!.identityRelays, [other.url]);
      expect(messageRelaysOn(gone).single.id, chosen.id);
    });

    test('and set iolite up without its silent relays, receives them '
        'too', () async {
      relay.publish(
        await listOfAlice(10002, [
          ['r', relay.url],
          ['r', MockRelay().url],
        ]),
      );
      final session = await open(identity: nsecOfAlice());
      await _until(() => session.status == SessionStatus.needsDataKey);
      await session.setUp();
      await _until(() => messageRelaysOn(relay).isNotEmpty);
      expect(session.chat!.hasDmRelays, isTrue);
    });

    test('is not the one that names no relay on purpose', () async {
      final none = await listOfAlice(10050, const []);
      relay.publish(none);
      final session = await open(identity: nsecOfAlice());
      await _until(() => session.chat?.hasDmRelays == false);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(messageRelaysOn(relay).single.id, none.id);
    });
  });

  test('a list published just before the setup is kept', () async {
    final session = await open();
    await _until(() => session.status == SessionStatus.needsDataKey);
    // as if nothing told this device
    relay.events.add(await keyList(aliceData.publicKey));
    await session.setUp();
    expect(session.list.keys.single.pubkey, aliceData.publicKey);
    expect(session.dataSigners!.all, isEmpty);
    expect(session.backupDue, isFalse);
  });

  test('a data key the signer refuses to announce is not kept', () async {
    final signer = MoodySigner(nsecOfAlice());
    final session = await open(identity: signer);
    await _until(() => session.status == SessionStatus.needsDataKey);
    signer.refuses = true;
    await expectLater(session.setUp(), throwsA(isA<SignerRequestException>()));
    await expectLater(
      session.setUpDataKey(aliceData),
      throwsA(isA<SignerRequestException>()),
    );
    expect(session.dataSigners!.all, isEmpty);
    expect(session.status, SessionStatus.needsDataKey);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(home.events, isEmpty);

    signer.refuses = false;
    await session.setUp();
    expect(session.status, SessionStatus.ready);
    expect(session.relaysProblem, isNull);
    expect(session.list.keys.single.pubkey, isNot(aliceData.publicKey));
    expect(session.backupDue, isTrue);
  });

  test('a data key whose relays nobody knows has the user asked for them, and '
      'publishes them', () async {
    relay.publish(await keyList(aliceData.publicKey));
    final signer = MoodySigner(nsecOfAlice());
    final session = await open(identity: signer, dataKeys: [aliceData]);
    await _until(() => session.status == SessionStatus.needsDataRelays);
    session.chat!.setDraft('any', 'a draft');
    final asked = signer.asked;

    await session.setDataRelays([data.url]);
    expect(session.status, SessionStatus.ready);
    await _until(() => listOf(aliceData) != null);
    expect(published(aliceData), naming([data.url]));
    await _until(() => dataOn(data).isNotEmpty);
    expect(dataOn(relay), isEmpty);
    expect(dataOn(home), isEmpty);
    // the relays of the data are the affair of the data key
    expect(signer.asked, asked);
  });

  test('a data key made here takes the recommended relays at once, and is '
      'to be backed up', () async {
    final session = await open();
    await _until(() => session.status == SessionStatus.needsDataKey);
    final statuses = <SessionStatus>[];
    session.addListener(() => statuses.add(session.status));

    await session.setUp();
    expect(session.status, SessionStatus.ready);
    expect(statuses, isNot(contains(SessionStatus.needsDataRelays)));
    expect(session.chat!.dataRelays, recommendedDataRelays);
    expect(session.backupDue, isTrue);
    expect(session.identityBackupDue, isFalse);
    final made = session.dataSigners!.all.single;
    await _until(() => listOf(made) != null);
    expect(published(made), naming(recommendedDataRelays));
    await closeLast();

    expect((await open()).backupDue, isTrue);
  });

  test('a data key brought along stays on the relays its list names, and has '
      'no backup due', () async {
    final list = await relaysOf(aliceData, [data.url]);
    home.publish(list);
    final session = await open();
    await _until(() => session.status == SessionStatus.needsDataKey);
    await session.setUpDataKey(aliceData);
    expect(session.status, SessionStatus.ready);
    expect(session.chat!.dataRelays, [data.url]);
    expect(session.backupDue, isFalse);
    expect(listOf(aliceData)!.id, list.id);
  });

  group('data kept on the private relays of the identity', () {
    late Nip01Event before;

    setUp(() async {
      before = await privateRelays([data.url]);
      relay
        ..publish(before)
        ..publish(await keyList(aliceData.publicKey));
    });

    List<Nip01Event> privateListsOn(MockRelay relay) => relay.matchingEvents(
      Filter(kinds: [kPrivateRelaysKind], authors: [alice.publicKey]),
    );

    test('stays there, and its data key says so, once', () async {
      final signer = MoodySigner(nsecOfAlice());
      final session = await open(
        identity: signer,
        dataKeys: [aliceData],
        offered: [data.url],
      );
      await _until(() => session.status == SessionStatus.ready);
      expect(session.chat!.dataRelays, [data.url]);
      await _until(() => listOf(aliceData) != null);
      expect(published(aliceData), naming([data.url]));
      expect(privateListsOn(relay).single.id, before.id);
      expect(signer.signed, isEmpty);
      final list = listOf(aliceData)!.id;
      await closeLast();

      final asked = signer.asked;
      final again = await open(identity: signer, offered: [data.url]);
      await _until(() => again.status == SessionStatus.ready);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(again.chat!.dataRelays, [data.url]);
      expect(listOf(aliceData)!.id, list);
      expect(signer.asked, asked);
    });

    test('is found by a device that only gets its data key later', () async {
      final session = await open(offered: [data.url]);
      await _until(() => session.status == SessionStatus.ready);
      expect(session.chat!.canWrite, isFalse);
      expect(session.chat!.dataRelays, isEmpty);

      await session.reachDataKey(aliceData);
      expect(session.status, SessionStatus.ready);
      expect(session.chat!.dataRelays, [data.url]);
    });

    test('goes on there while the home of the lists is silent, and no list is '
        'published', () async {
      final signer = MoodySigner(nsecOfAlice());
      final session = await open(
        identity: signer,
        dataKeys: [aliceData],
        offered: [data.url],
      );
      await _until(() => listOf(aliceData) != null);
      await closeLast();
      // as a device that has yet to give the key a list
      await store.delete(Tables.privateRelays, ['list:${aliceData.publicKey}']);
      await home.stop();
      expect(session.chat!.dataRelays, [data.url]);

      final again = await open(identity: signer, offered: [data.url]);
      expect(again.status, SessionStatus.ready);
      await again.refresh();
      expect(again.status, SessionStatus.ready);
      expect(again.relaysProblem, isNull);
      expect(again.chat!.dataRelays, [data.url]);
      await expectLater(
        again.setDataRelays([other.url]),
        throwsA(isA<RelayListNotReadException>()),
      );
    });

    test('is not reached while the identity does not decrypt where it '
        'is', () async {
      final signer = MoodySigner(nsecOfAlice());
      final session = await open(
        identity: signer,
        dataKeys: [aliceData],
        offered: [data.url],
      );
      await _until(() => session.list.keys.isNotEmpty);
      signer.refuses = true;
      await store.delete(Tables.privateRelays, [
        'current',
        'list:${aliceData.publicKey}',
      ]);
      home.events.clear();
      await closeLast();

      final again = await open(identity: signer, offered: [data.url]);
      await _until(() => again.relaysProblem != null);
      expect(again.status, SessionStatus.ready);
      expect(again.relaysProblem!.problem, SelfListProblem.notDecrypted);
      expect(listOf(aliceData), isNull);
    });

    group('that iolite does not offer', () {
      Future<Session> openAsked([NostrSigner? identity]) async {
        final session = await open(identity: identity, dataKeys: [aliceData]);
        await _until(() => session.relaysToConfirm.isNotEmpty);
        return session;
      }

      test('goes on there, and no list names them before the user '
          'agrees', () async {
        final signer = MoodySigner(nsecOfAlice());
        final session = await openAsked(signer);
        expect(session.relaysToConfirm, [data.url]);
        expect(session.status, SessionStatus.ready);
        expect(session.relaysProblem, isNull);
        session.chat!.setDraft('any', 'a draft');
        await _until(() => dataOn(data).isNotEmpty);
        await closeLast();
        expect(listOf(aliceData), isNull);
        expect(listOf(aliceData, on: data), isNull);

        final asked = signer.asked;
        final again = await openAsked(signer);
        expect(signer.asked, asked);
        await again.confirmDataRelays();
        expect(again.relaysToConfirm, isEmpty);
        expect(again.chat!.dataRelays, [data.url]);
        await _until(() => listOf(aliceData) != null);
        expect(published(aliceData), naming([data.url]));
        expect(signer.asked, asked);
        await closeLast();

        final last = await open(identity: signer);
        await last.refresh();
        expect(last.relaysToConfirm, isEmpty);
        expect(last.chat!.dataRelays, [data.url]);
      });

      test('asks about those only, and may move elsewhere instead', () async {
        relay.publish(
          await privateRelays([
            data.url,
            RelayUrl.parse(recommendedDataRelays.last),
          ]),
        );
        final session = await openAsked();
        expect(session.relaysToConfirm, [data.url]);

        await session.setDataRelays([other.url]);
        expect(session.relaysToConfirm, isEmpty);
        await _until(() => listOf(aliceData) != null);
        expect(published(aliceData), naming([other.url]));
      });

      test('asks nothing more once another device answered', () async {
        final session = await openAsked();
        final list = await relaysOf(aliceData, [other.url]);
        home.publish(list);
        await _until(() => session.relaysToConfirm.isEmpty);
        expect(session.chat!.dataRelays, [other.url]);
        await session.confirmDataRelays();
        expect(session.chat!.dataRelays, [other.url]);
        expect(listOf(aliceData)!.id, list.id);
      });

      test('asks nothing while a silent home may have a list', () async {
        await openAsked();
        await closeLast();
        await home.stop();
        final session = await open();
        await session.refresh();
        expect(session.status, SessionStatus.ready);
        expect(session.relaysToConfirm, isEmpty);
        expect(session.chat!.dataRelays, [data.url]);
      });

      test('asks for a key that replaces another too', () async {
        final session = await openAsked();
        final next = _factory.createWithNewKeyPair();
        await session.rotate(aliceData.publicKey, next, isNew: true);
        expect(session.relaysToConfirm, [data.url]);
        expect(session.chat!.dataRelays, [data.url]);
        await session.refresh();
        expect(listOf(next), isNull);

        await session.confirmDataRelays();
        await _until(() => listOf(next) != null);
        expect(published(next), naming([data.url]));
        expect(listOf(aliceData), isNull);
      });

      test('asks for a key the user brings too', () async {
        relay.events.removeWhere((event) => event.kind == kDataKeyListKind);
        final session = await open();
        await _until(() => session.status == SessionStatus.needsDataKey);
        await session.setUpDataKey(aliceData);
        expect(session.status, SessionStatus.ready);
        expect(session.relaysToConfirm, [data.url]);
        expect(session.chat!.dataRelays, [data.url]);
        await session.refresh();
        expect(listOf(aliceData), isNull);
      });
    });
  });

  test('a list another device changed moves the data', () async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    home.publish(await relaysOf(aliceData, [data.url], createdAt: now - 10));
    final session = await open();
    await _until(() => session.status == SessionStatus.needsDataKey);
    await session.addDataKey(aliceData);
    await _until(() => session.status == SessionStatus.ready);
    session.chat!.setDraft('any', 'a draft');
    await _until(() => dataOn(data).isNotEmpty);
    await closeLast();

    home.publish(await relaysOf(aliceData, [other.url], createdAt: now));
    final again = await open();
    await _until(() => dataOn(other).isNotEmpty);
    expect(dataOn(other).single.id, dataOn(data).single.id);
    expect(again.chat!.dataRelays, [other.url]);
  });

  test('a list another device changes meanwhile moves the data', () async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    home.publish(await relaysOf(aliceData, [data.url], createdAt: now - 10));
    final session = await open();
    await _until(() => session.status == SessionStatus.needsDataKey);
    await session.addDataKey(aliceData);
    await _until(() => session.status == SessionStatus.ready);
    session.chat!.setDraft('any', 'a draft');
    await _until(() => dataOn(data).isNotEmpty);

    home.publish(await relaysOf(aliceData, [other.url], createdAt: now));
    await _until(() => dataOn(other).isNotEmpty);
    expect(dataOn(other).single.id, dataOn(data).single.id);
    expect(session.chat!.dataRelays, [other.url]);
  });

  test('a home that lost a list gets it again, as it was signed', () async {
    final session = await open();
    await _until(() => session.status == SessionStatus.needsDataKey);
    await session.setUp();
    final made = session.dataSigners!.all.single;
    await _until(() => listOf(made) != null);
    final list = listOf(made)!.id;
    home.events.clear();

    // the queue may not know yet that the home took it
    await _until(() async {
      await session.refresh();
      return listOf(made) != null;
    });
    expect(listOf(made)!.id, list);
  });

  test('a list that a silent home may hold is not replaced', () async {
    final gone = MockRelay();
    relay.publish(await keyList(aliceData.publicKey));
    final session = await open(
      dataKeys: [aliceData],
      homes: [home.url, gone.url],
    );
    await _until(() => session.relaysProblem != null);
    expect(session.relaysProblem!.detail, contains(gone.url));
    expect(session.status, SessionStatus.ready);
    await expectLater(
      session.setDataRelays([other.url]),
      throwsA(isA<RelayListNotReadException>()),
    );
    expect(listOf(aliceData), isNull);

    final list = await relaysOf(aliceData, [data.url]);
    await gone.start(events: [list]);
    addTearDown(gone.stop);
    await _until(() async {
      await session.services.relayManager.reconnectClosedConnections();
      await session.refresh();
      return session.relaysProblem == null;
    });
    expect(session.chat!.dataRelays, [data.url]);
    // the home that did not have it does now
    await _until(() => listOf(aliceData)?.id == list.id);
  });

  test('an identity that did not decrypt a list is not asked again while the '
      'app is open', () async {
    final signer = MoodySigner(
      _factory.create((alice as Bip340Signer).privateKey!),
    )..refuses = true;
    relay.publish(await keyList(aliceData.publicKey));
    final session = await open(identity: signer);
    await _until(() => session.status == SessionStatus.unknown);
    expect(signer.asked, 1);
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(signer.asked, 1);
    expect(session.problem!.problem, SelfListProblem.notDecrypted);
  });

  test('an identity is asked for nothing before its first data key is '
      'chosen', () async {
    final signer = MoodySigner(
      _factory.create((alice as Bip340Signer).privateKey!),
    );
    relay.publish(await privateRelays([data.url]));
    final session = await open(identity: signer);
    await _until(() => session.status == SessionStatus.needsDataKey);
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(signer.asked, 0);

    await session.setUpDataKey(aliceData);
    expect(session.status, SessionStatus.ready);
    expect(session.chat!.dataRelays, [data.url]);
  });

  test('a first data key another device names meanwhile opens iolite '
      'here', () async {
    home.publish(await relaysOf(aliceData, [data.url]));
    final session = await open();
    await _until(() => session.status == SessionStatus.needsDataKey);

    relay.publish(await keyList(aliceData.publicKey));
    await _until(() => session.status == SessionStatus.ready);
    expect(session.chat!.dataRelays, [data.url]);
  });

  test('a data key another device replaces meanwhile is not written to any '
      'more', () async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    home.publish(await relaysOf(aliceData, [data.url]));
    final session = await open();
    await _until(() => session.status == SessionStatus.needsDataKey);
    await session.addDataKey(aliceData);
    await _until(() => session.status == SessionStatus.ready);
    expect(session.chat!.canWrite, isTrue);

    final next = _factory.createWithNewKeyPair();
    relay.publish(await keyList(next.publicKey, createdAt: now + 5));
    await _until(() => !session.chat!.canWrite);
    expect(session.chat!.unreachableKeys.single.pubkey, next.publicKey);

    await session.reachDataKey(next);
    expect(session.chat!.canWrite, isTrue);
    // the data stays where it was
    await _until(() => listOf(next) != null);
    expect(published(next), naming([data.url]));
  });

  test('a change keeps what the list says besides, and replaces the list '
      'everywhere', () async {
    final before = await relaysOf(
      aliceData,
      [data.url],
      besides: [
        ['client', 'other'],
      ],
      createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 - 10,
    );
    home.publish(before);
    data.publish(before);
    final session = await open();
    await _until(() => session.status == SessionStatus.needsDataKey);
    await session.addDataKey(aliceData);
    await _until(() => session.status == SessionStatus.ready);

    await session.setDataRelays([other.url]);
    await _until(() => listOf(aliceData)!.id != before.id);
    expect(published(aliceData), [
      ['r', other.url],
      ['client', 'other'],
    ]);
    final after = listOf(aliceData)!.id;
    // where the data goes, and where it was
    await _until(() => listOf(aliceData, on: other)?.id == after);
    await _until(() => listOf(aliceData, on: data)?.id == after);
  });

  test('a relay list that was not read is not rewritten, and the app '
      'opens', () async {
    relay.publish(await keyList(aliceData.publicKey));
    await home.stop();
    final session = await open(dataKeys: [aliceData]);
    await _until(() => session.relaysProblem != null);
    expect(session.status, SessionStatus.ready);
    await expectLater(
      session.setDataRelays([data.url]),
      throwsA(isA<RelayListNotReadException>()),
    );
  });

  test('a data key that is replaced leaves nothing on a relay that ignores '
      'its request to vanish', () async {
    home.publish(await relaysOf(aliceData, [data.url]));
    final session = await open();
    await _until(() => session.status == SessionStatus.needsDataKey);
    await session.addDataKey(aliceData);
    await _until(() => session.status == SessionStatus.ready);
    await session.chat!.send({alice.publicKey}, 'a note');
    session.chat!.setDraft('any', 'a draft');
    await _until(
      () => {for (final event in dataOn(data)) event.kind}.length == 2,
    );

    final next = _factory.createWithNewKeyPair();
    await session.rotate(aliceData.publicKey, next);
    await _until(() => dataOn(data).isEmpty);
    expect(
      {
        for (final event in data.matchingEvents(
          Filter(authors: [next.publicKey]),
        ))
          event.kind,
      },
      {kDataRecordKind, kDataStateKind, kRelayListKind},
    );

    await _until(() => listOf(aliceData) == null && listOf(next) != null);
    expect(published(next), naming([data.url]));
    // its home learns nothing of the data
    final asked = home.matchingEvents(
      Filter(kinds: [5, kVanishKind], authors: [aliceData.publicKey]),
    );
    expect(asked, hasLength(2));
    for (final request in asked) {
      expect(request.toJsonString(), isNot(contains(data.url)));
      expect(request.getTags('k'), anyOf(isEmpty, ['$kRelayListKind']));
    }
  });

  test('one deletion names no more than a relay takes', () async {
    final deletions = await signDeletions(alice, [
      for (var i = 0; i < kMaxDeleted + 1; i++)
        targetOfId('$i'.padLeft(64, '0'), i.isEven ? 0 : 1),
    ]);
    expect(deletions.map((deletion) => deletion.getTags('e').length), [
      kMaxDeleted,
      1,
    ]);
    expect(deletions.map((deletion) => deletion.getTags('k').toSet()), [
      {'0', '1'},
      {'0'},
    ]);
  });

  group('an account that is deleted', () {
    Future<Session> ready({List<RelayUrl> fallbacks = const []}) async {
      home.publish(await relaysOf(aliceData, [data.url]));
      final session = await open(fallbacks: fallbacks);
      await _until(() => session.status == SessionStatus.needsDataKey);
      await session.addDataKey(aliceData);
      await _until(() => session.status == SessionStatus.ready);
      return session;
    }

    List<Nip01Event> requestsOn(MockRelay relay) =>
        relay.matchingEvents(Filter(kinds: [kVanishKind]));

    test('leaves neither keys, messages, nor what waited to be sent', () async {
      final session = await ready();
      final services = opened.last.$2;
      await relay.stop();
      await session.chat!.send({alice.publicKey}, 'a note');
      expect(
        (await services.queue.listAll()).map((queued) => queued.account),
        contains(alice.publicKey),
      );
      expect(await services.secureStorage.readAll(), isNotEmpty);

      opened.removeLast();
      final left = await session.close(erases: true);
      expect(left.single.publicKey, aliceData.publicKey);
      expect(await services.secureStorage.readAll(), isEmpty);
      expect(await services.queue.listAll(), isEmpty);
      expect(deletedStores, ['iolite_${alice.publicKey}']);
      await services.close();
    });

    test('asks its relays to forget it, and the relays of its data to '
        'forget the data key', () async {
      final gone = MockRelay();
      final session = await ready(fallbacks: [gone.url]);
      final services = opened.last.$2;
      final requests = await session.signVanishRequests();
      expect(requestsOn(relay), isEmpty);

      expect(await session.vanish(requests), (
        asked: 2,
        erased: 0,
        partial: 1,
        silent: 1,
      ));
      final own = requestsOn(relay).single;
      expect(own.pubkey, alice.publicKey);
      expect(own.tags, [
        ['relay', 'ALL_RELAYS'],
      ]);
      final ofData = requestsOn(data).single;
      expect(ofData.pubkey, aliceData.publicKey);
      expect(ofData.tags, [
        ['relay', data.url],
      ]);
      expect(requestsOn(home).single.tags, [
        ['relay', home.url],
      ]);
      expect(listOf(aliceData), isNull);

      session.chat!.setDraft('any', 'written after the request');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(
        dataOn(data).where((event) => event.createdAt >= own.createdAt),
        isEmpty,
      );

      // the relays that did not answer are asked again without the account
      await services.queue.clearLocalAccountData(account: alice.publicKey);
      final again = await services.queue.listAll();
      expect(again.map((queued) => queued.event.kind), {kVanishKind, 5});
      expect(again.map((queued) => queued.id), contains(own.id));
      for (final queued in again) {
        expect(queued.event.pubkey, alice.publicKey);
        expect(queued.relays, [gone.url]);
      }
    });

    List<Nip01Event> deletionsOn(MockRelay relay) =>
        relay.matchingEvents(Filter(kinds: [5]));

    test('has what iolite knows of deleted by the relays that ignore a '
        'request to vanish', () async {
      final bob = _factory.createWithNewKeyPair();
      final session = await ready();
      relay.publish(
        await alice.sign(
          Nip01Event(
            pubkey: alice.publicKey,
            kind: 0,
            tags: const [],
            content: '{"name":"Alice"}',
          ),
        ),
      );
      relay.publish(
        await session.services.giftWrap.toGiftWrap(
          rumor: Nip01Event(
            pubkey: bob.publicKey,
            kind: kChatMessageKind,
            tags: [
              ['p', alice.publicKey],
            ],
            content: 'hello',
          ),
          recipientPubkey: alice.publicKey,
          customSigner: bob,
        ),
      );
      await _until(() => session.chat!.conversations.isNotEmpty);
      await session.chat!.send({bob.publicKey}, 'hello to you');
      session.chat!.setDraft('any', 'a draft');
      await _until(
        () => {for (final event in dataOn(data)) event.kind}.length == 2,
      );

      final result = await session.vanish(await session.signVanishRequests());
      expect(result, (asked: 1, erased: 0, partial: 1, silent: 0));
      expect(
        relay.events
            .where(
              (event) =>
                  event.pubkey == alice.publicKey ||
                  event.pTags.contains(alice.publicKey),
            )
            .map((event) => event.kind)
            .toSet(),
        {5, kVanishKind},
      );
      expect(dataOn(data), isEmpty);
      expect(deletionsOn(data).single.pubkey, aliceData.publicKey);
      expect(
        deletionsOn(data).single.toJsonString(),
        isNot(contains(alice.publicKey)),
      );
    });

    test('names nothing to the relays that follow the request', () async {
      final session = await ready();
      final infos = (session.services.relayInfo as FakeRelayInfo).infos;
      infos[relay.url] = infos[data.url] = RelayInfo(nips: [62]);
      session.chat!.setDraft('any', 'a draft');
      await _until(() => dataOn(data).isNotEmpty);

      final result = await session.vanish(await session.signVanishRequests());
      expect(result, (asked: 1, erased: 1, partial: 0, silent: 0));
      expect(requestsOn(data), hasLength(1));
      expect(deletionsOn(relay), isEmpty);
      expect(deletionsOn(data), isEmpty);
    });

    test('has its data key asked again when the relays of its data do not '
        'answer', () async {
      final session = await ready();
      final services = opened.last.$2;
      final requests = await session.signVanishRequests();
      await data.stop();
      await session.vanish(requests);
      await services.queue.clearLocalAccountData(account: alice.publicKey);
      final again = await services.queue.listAll();
      expect(again.map((queued) => queued.event.kind), {kVanishKind, 5});
      for (final queued in again) {
        expect(queued.event.pubkey, aliceData.publicKey);
        expect(queued.relays, [data.url]);
      }
    });

    test('has the files of its notes dropped, and not those the others '
        'open', () async {
      final session = await ready();
      final (chat, files) = (session.chat!, opened.last.$2.files);
      final fileKey = _factory.generateKeyPair();
      Future<String> send(String other, List<int> bytes) async {
        final hash = '${sha256.convert(bytes)}';
        files.blobs[_fileServer]![hash] = Uint8List.fromList(bytes);
        files.uploaders[hash] = aliceData.publicKey;
        final rumor = Nip01Event(
          pubkey: alice.publicKey,
          kind: kFileMessageKind,
          tags: [
            ['p', other],
            ['file-type', 'image/png'],
            ['encryption-algorithm', 'aes-gcm'],
            ['decryption-key', fileKey.privateKey],
            ['decryption-nonce', '00' * 12],
            ['x', hash],
          ],
          content: '$_fileServer/$hash',
        );
        data.publish(
          await sealData(
            aliceData,
            kind: kDataRecordKind,
            content: {'rumor': rumor.toJson()},
            createdAt: rumor.createdAt,
          ),
        );
        await _until(() => chat.holds(rumor.id));
        return hash;
      }

      await send(alice.publicKey, [1, 2, 3]);
      final shared = await send(aliceData.publicKey, [4, 5, 6]);
      await session.vanish(await session.signVanishRequests());
      expect(files.blobs[_fileServer]!.keys, [shared]);
    });

    test('cancels the messages a scheduler still holds', () async {
      final session = await ready();
      final scheduler = MockRelay();
      await scheduler.start();
      addTearDown(scheduler.stop);
      final key = _factory.generateKeyPair();
      await session.chat!.scheduled.keep(
        ScheduledMessage(
          ChatMessage.fromRumor(
            Nip01Event(
              pubkey: alice.publicKey,
              kind: kChatMessageKind,
              tags: [
                ['p', aliceData.publicKey],
              ],
              content: 'later',
              createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 86400,
            ),
          ),
          jobs: [
            ScheduledJob(
              id: 'a' * 64,
              recipient: aliceData.publicKey,
              privateKey: key.privateKey,
              requestId: 'b' * 64,
              scheduler: (pubkey: 'c' * 64, relay: scheduler.url),
            ),
          ],
        ),
      );

      await session.vanish(await session.signVanishRequests());
      await _until(
        () => scheduler.matchingEvents(Filter(kinds: [5])).isNotEmpty,
      );
      final cancellation = scheduler.events.single;
      expect(cancellation.pubkey, key.publicKey);
      expect(cancellation.getFirstTag('e'), 'b' * 64);
    });

    test('stays as it was when no relay answers', () async {
      final session = await ready();
      final services = opened.last.$2;
      final requests = await session.signVanishRequests();
      await relay.stop();
      expect(await session.vanish(requests), isNull);
      expect(requestsOn(data), isEmpty);
      expect(session.chat!.dataRelays, [data.url]);
      expect(
        (await services.queue.listAll()).where(
          (queued) => queued.event.kind == kVanishKind,
        ),
        isEmpty,
      );
    });
  });
}
