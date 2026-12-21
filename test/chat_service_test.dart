import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/chat_store.dart';
import 'package:iolite/src/chat/deliveries.dart';
import 'package:iolite/src/chat/file_cipher.dart';
import 'package:iolite/src/chat/file_servers.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/chat/search.dart';
import 'package:iolite/src/chat/wrap_keys.dart';
import 'package:iolite/src/data_keys/data_events.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';
import 'package:iolite/src/data_keys/data_signers.dart';
import 'package:iolite/src/event_cache.dart';
import 'package:iolite/src/signers/signer_codec.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

import 'fake_blossom.dart';
import 'moody_signer.dart';

const _factory = Bip340SignerFactory();
const _serverOne = 'https://one.blossom.test';
const _serverTwo = 'https://two.blossom.test';

/// Where iolite-server keeps files.
const _serverOfIolite = 'https://iolite.test';

/// Where Bob receives the files sent to him.
const _inboxOfBob = 'https://inbox.bob.test';

class _Device {
  final RelayManager relayManager;
  final PublishQueue queue;
  final ChatService chat;

  _Device(this.relayManager, this.queue, this.chat);

  Future<void> close() async {
    await chat.close();
    await queue.dispose();
    await relayManager.dispose();
  }
}

class _SpyCache extends MemoryDecryptionCache {
  final saved = <String>[];

  @override
  Future<void> save({
    required String accountPubkey,
    required String key,
    required String plaintext,
  }) {
    saved.add(plaintext);
    return super.save(
      accountPubkey: accountPubkey,
      key: key,
      plaintext: plaintext,
    );
  }
}

Future<_Device> _device(
  MockRelay relay,
  FakeBlossom blossom, {
  required NostrSigner identity,
  required List<NostrSigner> dataKeys,
  DataKeyList? list,
  LocalStore? store,
  List<RelayUrl>? dataRelays,
  String? fileServer,
  Duration copyWait = const Duration(minutes: 1),
}) async {
  final relayManager = RelayManager(
    nostrTransportFactory: webSocketTransportFactory(),
  );
  final reqs = RelayReqs(
    relayManager: relayManager,
    eventVerifier: Bip340EventVerifier(),
  );
  final cache = MemoryEventCache();
  final checks = MemoryLookupCheckStore();
  final nip65 = Nip65Fetcher(
    reqs: reqs,
    relays: [relay.url],
    cache: cache,
    checks: checks,
  );
  final dmRelays = DmRelaysFetcher(
    reqs: reqs,
    nip65Fetcher: nip65,
    relays: [relay.url],
    cache: cache,
    checks: checks,
  );
  final signers = DataSigners(
    storage: const FlutterSecureStorage(),
    identityPubkey: identity.publicKey,
    codec: SignerCodec(
      relayReqs: reqs,
      relayPublishes: RelayPublishes(relayManager: relayManager),
      signerFactory: _factory,
      bunkerAuthCallback: (_) {},
    ),
    cache: MemoryDecryptionCache(),
  );
  for (final key in dataKeys) {
    await signers.add(key);
  }
  final blossomServers = BlossomServersFetcher(
    reqs: reqs,
    nip65Fetcher: nip65,
    relays: [relay.url],
  );
  late final WrapKeys wrapKeys;
  final queue = PublishQueue.withDostr(
    relayManager,
    store: MemoryPublishQueueStore(),
    relayListFn: fetcherUrlListFn(
      nip65: nip65,
      dmRelays: dmRelays,
      blossomServers: blossomServers,
    ),
    authPolicyOf: (event, _) => switch (wrapKeys[event.id]) {
      final key? => AuthPolicy.allow(key),
      null => null,
    },
  )..start();
  wrapKeys = WrapKeys(
    store: SqliteLocalStore.inMemory(),
    queue: queue,
    relayManager: relayManager,
    signerFactory: _factory,
  );
  final follows = OutboxFetcher(
    reqs: reqs,
    kind: kFollowListKind,
    nip65Fetcher: nip65,
    relays: [relay.url],
  );
  final chat = ChatService(
    identity: identity,
    dataSigners: signers,
    giftWrap: GiftWrap(
      signer: () => identity,
      eventVerifier: Bip340EventVerifier(),
      signerFactory: _factory,
    ),
    relayManager: relayManager,
    reqs: reqs,
    publishes: RelayPublishes(relayManager: relayManager),
    signerFactory: _factory,
    queue: queue,
    wrapKeys: wrapKeys,
    dmRelaysFetcher: dmRelays,
    blossom: Blossom(
      httpClient: blossom.client,
      getUserServerList: (pubkey) async {
        final lookup = await blossomServers.lookup(pubkey);
        return lookup is EventFound ? blossomServersOf(lookup.event) : null;
      },
    ),
    blossomServers: blossomServers,
    followsFetcher: follows,
    inboxServersFetcher: OutboxFetcher(
      reqs: reqs,
      kind: kInboxServersKind,
      nip65Fetcher: nip65,
      relays: [relay.url],
    ),
    proposedFileServer: fileServer,
    defaultFileServers: const [_serverOne, _serverTwo],
    httpClient: blossom.client,
    copyWait: copyWait,
    store: ChatStore(store ?? SqliteLocalStore.inMemory()),
    list:
        list ??
        DataKeyList(
          keys: [
            for (final key in dataKeys)
              DataKey(pubkey: key.publicKey, scope: kDmScope),
          ],
        ),
    dataRelays: dataRelays ?? [relay.url],
  );
  await chat.start();
  return _Device(relayManager, queue, chat);
}

Future<List<Nip01Event>> _relayLists(MockRelay relay, NostrSigner user) async =>
    [
      await user.sign(
        Nip01Event(
          pubkey: user.publicKey,
          kind: 10002,
          tags: [
            ['r', relay.url],
          ],
          content: '',
        ),
      ),
      await user.sign(
        Nip01Event(
          pubkey: user.publicKey,
          kind: 10050,
          tags: [
            ['relay', relay.url],
          ],
          content: '',
        ),
      ),
    ];

Future<void> _until(FutureOr<bool> Function() condition) async {
  final waited = Stopwatch()..start();
  while (!await condition()) {
    if (waited.elapsed > const Duration(seconds: 15)) {
      fail('condition not met after 15 seconds');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

List<Nip01Event> _wrapsFor(MockRelay relay, String pubkey) =>
    relay.matchingEvents(
      Filter(kinds: [GiftWrap.kGiftWrapEventKind], pTags: [pubkey]),
    );

/// What the data key [pubkey] keeps on [relay].
List<Nip01Event> _dataOf(MockRelay relay, String pubkey) =>
    relay.matchingEvents(
      Filter(kinds: [kDataRecordKind, kDataStateKind], authors: [pubkey]),
    );

void main() {
  late MockRelay relay;
  late FakeBlossom blossom;
  late NostrSigner alice, aliceData, bob, bobData;
  final devices = <_Device>[];
  final stores = <LocalStore>[];

  /// Closed once the devices that write to it are.
  LocalStore newStore() {
    final store = SqliteLocalStore.inMemory();
    stores.add(store);
    return store;
  }

  Future<_Device> open({
    required NostrSigner identity,
    required List<NostrSigner> dataKeys,
    DataKeyList? list,
    LocalStore? store,
    List<RelayUrl>? dataRelays,
    String? fileServer,
    Duration copyWait = const Duration(minutes: 1),
  }) async {
    final device = await _device(
      relay,
      blossom,
      identity: identity,
      dataKeys: dataKeys,
      list: list,
      store: store,
      dataRelays: dataRelays,
      fileServer: fileServer,
      copyWait: copyWait,
    );
    devices.add(device);
    return device;
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    alice = _factory.createWithNewKeyPair();
    aliceData = _factory.createWithNewKeyPair();
    bob = _factory.createWithNewKeyPair();
    bobData = _factory.createWithNewKeyPair();
    blossom = FakeBlossom([_serverOne, _serverTwo]);
    relay = MockRelay();
    await relay.start(
      events: [
        ...await _relayLists(relay, alice),
        ...await _relayLists(relay, bob),
      ],
    );
  });

  tearDown(() async {
    for (final device in devices) {
      await device.close();
    }
    devices.clear();
    for (final store in stores) {
      await store.close();
    }
    stores.clear();
    await relay.stop();
  });

  List<String> contentsOf(_Device device) => [
    for (final conversation in device.chat.conversations)
      for (final message in conversation.messages) message.content,
  ];

  // two messages of the same second are not in the order they were sent
  ChatMessage named(Conversation conversation, String content) =>
      conversation.messages.singleWhere((m) => m.content == content);

  test(
    'the copy of a sent message goes to the data key, not the identity',
    () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);

      await a.chat.send({bob.publicKey}, 'hello bob');

      await _until(() => b.chat.conversations.isNotEmpty);
      final received = b.chat.conversations.single.last!;
      expect(received.content, 'hello bob');
      expect(received.sender, alice.publicKey);

      await _until(() => _dataOf(relay, aliceData.publicKey).isNotEmpty);
      expect(_wrapsFor(relay, bob.publicKey), hasLength(1));
      expect(_dataOf(relay, aliceData.publicKey), hasLength(1));
      expect(_wrapsFor(relay, alice.publicKey), isEmpty);
    },
  );

  test('another device reads the sent copy with the data key alone', () async {
    final first = await open(identity: alice, dataKeys: [aliceData]);
    await first.chat.send({bob.publicKey}, 'from my phone');
    await _until(() => _dataOf(relay, aliceData.publicKey).isNotEmpty);

    // the identity of this device refuses every request
    final second = await open(
      identity: _factory.readOnly(alice.publicKey),
      dataKeys: [_factory.create((aliceData as Bip340Signer).privateKey!)],
    );
    await _until(() => second.chat.conversations.isNotEmpty);
    final copy = second.chat.conversations.single.last!;
    expect(copy.content, 'from my phone');
    expect(copy.sender, alice.publicKey);
    expect(copy.id, first.chat.conversations.single.last!.id);
  });

  test('every active key gets a copy', () async {
    final second = _factory.createWithNewKeyPair();
    final a = await open(identity: alice, dataKeys: [aliceData, second]);
    await a.chat.send({bob.publicKey}, 'twice');
    await _until(() => _dataOf(relay, second.publicKey).isNotEmpty);
    expect(_dataOf(relay, aliceData.publicKey), hasLength(1));
    expect(_dataOf(relay, second.publicKey), hasLength(1));
  });

  test('a data key makes no gift wrap and gets none', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    a.chat.setDraft(conversation.id, 'a draft');
    await a.chat.send({bob.publicKey}, 'hello');
    await _until(() => contentsOf(b).isNotEmpty);
    await a.chat.deleteMessage(named(conversation, 'hello'));
    await _until(
      () => relay
          .matchingEvents(Filter(kinds: [5], authors: [aliceData.publicKey]))
          .isNotEmpty,
    );

    final wraps = relay.matchingEvents(
      Filter(kinds: [GiftWrap.kGiftWrapEventKind]),
    );
    expect(wraps, isNotEmpty);
    expect(wraps.expand((wrap) => wrap.pTags).toSet(), {bob.publicKey});
    expect(
      relay
          .matchingEvents(Filter(authors: [aliceData.publicKey]))
          .map((event) => event.kind)
          .toSet(),
      {kDataRecordKind, kDataStateKind, 5},
    );
  });

  test('nothing a data key publishes names the user or who they write '
      'to', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    a.chat.setDisappearAfter(conversation.id, 3600);
    a.chat.setBlocked(_factory.createWithNewKeyPair().publicKey, true);
    await a.chat.send({bob.publicKey}, 'for an hour');
    await _until(() => _dataOf(relay, aliceData.publicKey).length == 3);

    for (final event in _dataOf(relay, aliceData.publicKey)) {
      final visible = event.toJsonString();
      for (final secret in [
        alice.publicKey,
        bob.publicKey,
        conversation.id,
        'iolite',
      ]) {
        expect(visible, isNot(contains(secret)));
      }
    }
    final sent = conversation.last!;
    final copy = relay
        .matchingEvents(
          Filter(kinds: [kDataRecordKind], authors: [aliceData.publicKey]),
        )
        .single;
    expect(copy.createdAt, lessThan(sent.createdAt));
    expect(expirationOf(copy)! % (24 * 60 * 60), 0);
    expect(expirationOf(copy), greaterThanOrEqualTo(sent.expiresAt!));
  });

  test('a gift wrap to a data key is never read', () async {
    final mallory = _factory.createWithNewKeyPair();
    final forged =
        await GiftWrap(
          signer: () => mallory,
          eventVerifier: Bip340EventVerifier(),
          signerFactory: _factory,
        ).toGiftWrap(
          rumor: Nip01Event(
            pubkey: alice.publicKey,
            kind: kChatMessageKind,
            tags: [
              ['p', bob.publicKey],
            ],
            content: 'I never wrote this',
          ),
          recipientPubkey: aliceData.publicKey,
        );
    relay.publish(forged);

    final a = await open(identity: alice, dataKeys: [aliceData]);
    await a.chat.send({bob.publicKey}, 'real');
    await _until(() => _dataOf(relay, aliceData.publicKey).isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(contentsOf(a), ['real']);
  });

  test('a message whose rumor is not from its seal is dropped', () async {
    final mallory = _factory.createWithNewKeyPair();
    final forged =
        await GiftWrap(
          signer: () => mallory,
          eventVerifier: Bip340EventVerifier(),
          signerFactory: _factory,
        ).toGiftWrap(
          rumor: Nip01Event(
            pubkey: bob.publicKey,
            kind: kChatMessageKind,
            tags: [
              ['p', alice.publicKey],
            ],
            content: 'not from bob',
          ),
          recipientPubkey: alice.publicKey,
        );
    relay.publish(forged);

    final a = await open(identity: alice, dataKeys: [aliceData]);
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(a.chat.conversations, isEmpty);
  });

  test('a newer draft takes the place of the older one', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final conversation = a.chat.conversationWith({bob.publicKey});

    a.chat.setDraft(conversation.id, 'first');
    await _until(() => _dataOf(relay, aliceData.publicKey).length == 1);
    final first = _dataOf(relay, aliceData.publicKey).single;

    a.chat.setDraft(conversation.id, 'second');
    await _until(
      () => _dataOf(relay, aliceData.publicKey).single.id != first.id,
    );
    expect(_dataOf(relay, aliceData.publicKey).single.dTag, first.dTag);

    final other = await open(identity: alice, dataKeys: [aliceData]);
    await _until(() => other.chat.draft(conversation.id) == 'second');

    // the other device goes on at the same address
    other.chat.setDraft(conversation.id, 'third');
    await _until(() => a.chat.draft(conversation.id) == 'third');
    expect(_dataOf(relay, aliceData.publicKey).single.dTag, first.dTag);
  });

  test('a state written at two addresses keeps one', () async {
    final name = draftOf(conversationIdOf({alice.publicKey, bob.publicKey}));
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 60;
    Future<Nip01Event> draft(String d, String text, int createdAt) => sealData(
      aliceData,
      kind: kDataStateKind,
      tags: [
        ['d', d],
      ],
      content: {'name': name, 'content': text},
      createdAt: createdAt,
    );
    relay.publish(await draft('a', 'older', now));
    relay.publish(await draft('c', 'same time', now + 1));
    relay.publish(await draft('b', 'same time too', now + 1));

    final a = await open(identity: alice, dataKeys: [aliceData]);
    final other = await open(identity: alice, dataKeys: [aliceData]);
    await _until(() => _dataOf(relay, aliceData.publicKey).length == 1);
    expect(_dataOf(relay, aliceData.publicKey).single.dTag, 'b');
    final id = conversationIdOf({alice.publicKey, bob.publicKey});
    expect(a.chat.draft(id), 'same time too');
    expect(other.chat.draft(id), 'same time too');
  });

  group('data relays', () {
    late MockRelay one, two;

    setUp(() async {
      one = MockRelay();
      two = MockRelay();
      await one.start();
      await two.start();
    });

    tearDown(() async {
      await one.stop();
      await two.stop();
    });

    Set<String> idsOn(MockRelay relay) => {
      for (final event in _dataOf(relay, aliceData.publicKey)) event.id,
    };

    /// Alice with a message to Bob and a draft, on her data relay.
    Future<(_Device, Conversation)> withData({LocalStore? store}) async {
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [one.url],
        store: store,
      );
      final conversation = a.chat.conversationWith({bob.publicKey});
      a.chat.setDraft(conversation.id, 'a draft');
      await a.chat.send({bob.publicKey}, 'hello');
      await _until(() => idsOn(one).length == 2);
      return (a, conversation);
    }

    test('the data goes to them alone', () async {
      await withData();
      expect(_dataOf(relay, aliceData.publicKey), isEmpty);
      expect(one.events.map((event) => event.pubkey).toSet(), {
        aliceData.publicKey,
      });
    });

    test('a new one gets the same events, the old one being gone', () async {
      final (a, conversation) = await withData();
      final ids = idsOn(one);
      await one.stop();

      a.chat.setDataRelays([two.url]);
      await _until(() => idsOn(two).length == 2);
      expect(idsOn(two), ids);

      final other = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [two.url],
      );
      await _until(
        () =>
            contentsOf(other).isNotEmpty &&
            other.chat.draft(conversation.id) == 'a draft',
      );
      expect(contentsOf(other), ['hello']);
    });

    test('what is written during a change reaches the new one', () async {
      final (a, _) = await withData();
      final sent = [
        for (var i = 0; i < 5; i++) a.chat.send({bob.publicKey}, 'message $i'),
      ];
      a.chat.setDataRelays([two.url]);
      await Future.wait(sent);
      await _until(() => idsOn(two).length == 7);
    });

    test('a change made while the app was closed is followed', () async {
      final store = newStore();
      await withData(store: store);
      final ids = idsOn(one);
      await devices.removeLast().close();

      await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [one.url, two.url],
        store: store,
      );
      await _until(() => idsOn(two).length == 2);
      expect(idsOn(two), ids);
    });

    test('a device copies what another one wrote too', () async {
      await withData();
      final other = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [one.url],
      );
      await _until(() => contentsOf(other).isNotEmpty);
      await _until(() => other.chat.conversations.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      other.chat.setDataRelays([two.url]);
      await _until(() => idsOn(two).length == 2);
      expect(idsOn(two), idsOn(one));
    });

    test('without any, the data waits on this device', () async {
      final store = newStore();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [],
        store: store,
      );
      await a.chat.send({bob.publicKey}, 'hello');
      await _until(() => _wrapsFor(relay, bob.publicKey).isNotEmpty);
      await devices.removeLast().close();

      final again = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [],
        store: store,
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      for (final relay in [relay, one, two]) {
        expect(_dataOf(relay, aliceData.publicKey), isEmpty);
      }
      again.chat.setDataRelays([one.url]);
      await _until(() => idsOn(one).isNotEmpty);
      expect(idsOn(one), (await store.readAll(Tables.dataEvents)).keys.toSet());
    });

    test('what was deleted is not copied', () async {
      final store = newStore();
      final (a, conversation) = await withData(store: store);
      final copy = (await a.chat.store.copies()).values.single.values.single;
      await a.chat.deleteMessage(named(conversation, 'hello'));
      a.chat.setDataRelays([two.url]);
      // the draft and the deletion
      await _until(() => idsOn(two).length == 2);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(idsOn(two), isNot(contains(copy)));
      expect(await store.read(Tables.dataEvents, copy), isNull);
    });

    test('what disappears leaves the copy this device keeps', () async {
      final store = newStore();
      final (a, conversation) = await withData(store: store);
      a.chat.setDisappearAfter(conversation.id, 1);
      await a.chat.send({bob.publicKey}, 'for a second');
      final copies = await a.chat.store.copies();
      final copy =
          copies[named(conversation, 'for a second').id]!.values.single;
      expect(await store.read(Tables.dataEvents, copy), isNotNull);
      await _until(() => contentsOf(a).length == 1);
      await _until(
        () async => await store.read(Tables.dataEvents, copy) == null,
      );
      // before the store, which it still writes to
      await devices.removeLast().close();
    });

    test('what was written before the events were kept is written '
        'again', () async {
      final store = newStore();
      final (_, conversation) = await withData(store: store);
      await devices.removeLast().close();
      final kept = await store.readAll(Tables.dataEvents);
      await store.delete(Tables.dataEvents, kept.keys);
      await store.delete(Tables.privateRelays, ['filled']);

      await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [two.url],
        store: store,
      );
      await _until(() => idsOn(two).length == 2);
      final other = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [two.url],
      );
      await _until(
        () =>
            contentsOf(other).isNotEmpty &&
            other.chat.draft(conversation.id) == 'a draft',
      );
    });

    test('the events of a key that left the list stay behind', () async {
      final second = _factory.createWithNewKeyPair();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData, second],
        dataRelays: [one.url],
      );
      await a.chat.send({bob.publicKey}, 'hello');
      await _until(() => idsOn(one).isNotEmpty);
      a.chat.updateList(a.chat.list.withoutKey(aliceData.publicKey, kDmScope));
      a.chat.setDataRelays([two.url]);
      await _until(() => _dataOf(two, second.publicKey).isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(idsOn(two), isEmpty);
    });

    test('one that refuses the data key says so until it takes it', () async {
      final store = newStore();
      two.rejectEventsWith = 'restricted: not a member';
      final (a, conversation) = await withData(store: store);
      a.chat.setDataRelays([one.url, two.url]);
      await _until(() => a.chat.dataRelayRefusals.isNotEmpty);
      expect(a.chat.dataRelayRefusals, {two.url: 'restricted: not a member'});

      // it is known at the next launch too
      await devices.removeLast().close();
      final again = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [one.url, two.url],
        store: store,
      );
      expect(again.chat.dataRelayRefusals.keys, [two.url]);

      await again.chat.retryDataRelays();
      await _until(() => again.chat.dataRelayRefusals.isNotEmpty);
      expect(idsOn(two), isEmpty);

      two.rejectEventsWith = null;
      await again.chat.retryDataRelays();
      await _until(() => idsOn(two).length == 2);
      expect(idsOn(two), idsOn(one));
      expect(again.chat.draft(conversation.id), 'a draft');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(again.chat.dataRelayRefusals, isEmpty);
    });

    test('one that takes the data key at last gets what it missed', () async {
      two.rejectEventsWith = 'blocked: not on the white list';
      final (a, _) = await withData();
      a.chat.setDataRelays([one.url, two.url]);
      await _until(() => a.chat.dataRelayRefusals.isNotEmpty);

      two.rejectEventsWith = null;
      await a.chat.send({bob.publicKey}, 'again');
      await _until(
        () =>
            two
                .matchingEvents(
                  Filter(
                    kinds: [kDataRecordKind],
                    authors: [aliceData.publicKey],
                  ),
                )
                .length ==
            2,
      );
    });

    test('one that does not serve the data key says so', () async {
      two.closeRequestsWith = 'restricted: members only';
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [one.url, two.url],
      );
      await _until(() => a.chat.dataRelayRefusals.isNotEmpty);
      expect(a.chat.dataRelayRefusals, {two.url: 'restricted: members only'});

      two.closeRequestsWith = null;
      await a.chat.retryDataRelays();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(a.chat.dataRelayRefusals, isEmpty);
    });

    test('one that does not answer refuses nothing', () async {
      await two.stop();
      final (a, _) = await withData();
      a.chat.setDataRelays([one.url, two.url]);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(a.chat.dataRelayRefusals, isEmpty);
    });
  });

  group('message relays', () {
    List<Nip01Event> listsOn(MockRelay relay) => relay.matchingEvents(
      Filter(kinds: [10050], authors: [alice.publicKey]),
    );

    Future<Nip01Event> listOf(List<MockRelay> relays, {int later = 1}) =>
        alice.sign(
          Nip01Event(
            pubkey: alice.publicKey,
            kind: 10050,
            tags: [
              for (final relay in relays) ['relay', relay.url],
            ],
            content: '',
            createdAt: listsOn(relay).single.createdAt + later,
          ),
        );

    Future<MockRelay> anInbox({bool answers = true}) async {
      final inbox = MockRelay(answerEvents: answers);
      await inbox.start();
      addTearDown(inbox.stop);
      return inbox;
    }

    test('a new list reaches them before the senders find it', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final before = listsOn(relay).single.id;
      final inbox = await anInbox(answers: false);

      await a.chat.publishDmRelays([inbox.url]);
      await _until(() => listsOn(inbox).isNotEmpty);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(listsOn(relay).single.id, before);

      // a relay that says nothing does not hold it back for long
      await _until(() => listsOn(relay).single.id != before);
      expect(listsOn(relay).single.id, listsOn(inbox).single.id);
    });

    test('closing right after a new list still sends it everywhere', () async {
      final inbox = await anInbox(answers: false);
      final before = listsOn(relay).single.id;
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.publishDmRelays([inbox.url]);
      devices.remove(a);
      final closing = Stopwatch()..start();
      await a.chat.close();
      expect(closing.elapsed, lessThan(const Duration(seconds: 3)));
      await _until(() => listsOn(relay).single.id != before);
      await a.queue.dispose();
      await a.relayManager.dispose();
    });

    test('those that lack the list get it at launch, unsigned again', () async {
      final inbox = await anInbox();
      final chosen = await listOf([relay, inbox]);
      relay.publish(chosen);

      await open(
        identity: _factory.readOnly(alice.publicKey),
        dataKeys: [aliceData],
      );
      await _until(() => listsOn(inbox).isNotEmpty);
      expect(listsOn(inbox).single.id, chosen.id);
      expect(relay.receivedEvents.where((e) => e.kind == 10050), isEmpty);
    });

    test(
      'a list the senders did not get goes out at the next launch',
      () async {
        final store = newStore();
        final newer = await listOf([relay], later: 10);
        await ChatStore(store).putMessageRelays(newer);
        await open(identity: alice, dataKeys: [aliceData], store: store);
        await _until(() => listsOn(relay).single.id == newer.id);
      },
    );

    test(
      'one that does not serve the identity says so until it does',
      () async {
        final a = await open(identity: alice, dataKeys: [aliceData]);
        await _until(() => a.chat.servesIdentity(relay.url));
        expect(a.chat.messageRelayRefusals, isEmpty);

        final other = MockRelay();
        await other.start();
        addTearDown(other.stop);
        other.closeRequestsWith = 'restricted: members only';
        await a.chat.publishDmRelays([relay.url, other.url]);
        await _until(() => a.chat.messageRelayRefusals.isNotEmpty);
        expect(a.chat.messageRelayRefusals, {
          other.url: 'restricted: members only',
        });
        expect(a.chat.servesIdentity(other.url), isFalse);
        expect(a.chat.dataRelayRefusals, isEmpty);

        other.closeRequestsWith = null;
        a.chat.retryMessageRelays();
        await _until(() => a.chat.servesIdentity(other.url));
        expect(a.chat.messageRelayRefusals, isEmpty);

        // one that left the list refuses nothing any more
        other.closeRequestsWith = 'restricted: members only';
        a.chat.retryMessageRelays();
        await _until(() => a.chat.messageRelayRefusals.isNotEmpty);
        await a.chat.publishDmRelays([relay.url]);
        expect(a.chat.messageRelayRefusals, isEmpty);
      },
    );

    test('one that does not answer refuses nothing', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final gone = MockRelay();
      await a.chat.publishDmRelays([relay.url, gone.url]);
      await _until(() => a.chat.servesIdentity(relay.url));
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(a.chat.messageRelayRefusals, isEmpty);
      expect(a.chat.servesIdentity(gone.url), isFalse);
    });

    test(
      'an ignored event is never opened, at the next launch either',
      () async {
        final store = newStore();
        final giftWrap = GiftWrap(
          signer: () => bob,
          eventVerifier: Bip340EventVerifier(),
          signerFactory: _factory,
        );
        Future<Nip01Event> messageToAlice(String content) async =>
            giftWrap.toGiftWrap(
              rumor: giftWrap.createRumor(
                content: content,
                kind: kChatMessageKind,
                tags: [
                  ['p', alice.publicKey],
                ],
              ),
              recipientPubkey: alice.publicKey,
            );
        final a = await open(
          identity: alice,
          dataKeys: [aliceData],
          store: store,
        );
        final ignored = await messageToAlice('ignored');
        await a.chat.ignore(ignored.id);
        relay
          ..publish(ignored)
          ..publish(await messageToAlice('read'));
        await _until(() => contentsOf(a).isNotEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(contentsOf(a), ['read']);

        await devices.removeLast().close();
        final again = await open(
          identity: alice,
          dataKeys: [aliceData],
          store: store,
        );
        await _until(() => again.chat.servesIdentity(relay.url));
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(contentsOf(again), ['read']);
      },
    );
  });

  group('relays of the relay list', () {
    late MockRelay listed;

    setUp(() async {
      listed = MockRelay();
      await listed.start();
    });

    tearDown(() => listed.stop());

    Future<Nip01Event> messageTo(NostrSigner recipient, String content) {
      final giftWrap = GiftWrap(
        signer: () => bob,
        eventVerifier: Bip340EventVerifier(),
        signerFactory: _factory,
      );
      return giftWrap.toGiftWrap(
        rumor: giftWrap.createRumor(
          content: content,
          kind: kChatMessageKind,
          tags: [
            ['p', recipient.publicKey],
          ],
        ),
        recipientPubkey: recipient.publicKey,
      );
    }

    Future<Nip01Event> relayListOf(
      NostrSigner user,
      List<MockRelay> relays,
    ) async {
      final current = relay.matchingEvents(
        Filter(kinds: [10002], authors: [user.publicKey]),
      );
      return user.sign(
        Nip01Event(
          pubkey: user.publicKey,
          kind: 10002,
          tags: [
            for (final relay in relays) ['r', relay.url],
          ],
          content: '',
          createdAt: current.isEmpty ? null : current.single.createdAt + 1,
        ),
      );
    }

    test('without a kind 10050, the messages left there are read, and a '
        'removal deletes them there', () async {
      final carol = _factory.createWithNewKeyPair();
      relay.publish(await relayListOf(carol, [listed]));
      final wrap = await messageTo(carol, 'sent by another client');
      listed.publish(wrap);

      final c = await open(
        identity: carol,
        dataKeys: [_factory.createWithNewKeyPair()],
      );
      await _until(() => contentsOf(c).isNotEmpty);
      expect(contentsOf(c), ['sent by another client']);
      expect(c.chat.hasDmRelays, isFalse);
      expect(c.chat.identityRelays, isEmpty);

      await c.chat.removeConversation(c.chat.conversations.single);
      await _until(() => _wrapsFor(listed, carol.publicKey).isEmpty);
      final deletion = listed
          .matchingEvents(
            Filter(kinds: [kDeletionKind], authors: [carol.publicKey]),
          )
          .single;
      expect(deletion.getFirstTag('e'), wrap.id);
    });

    test('one that refuses the identity says nothing', () async {
      listed.closeRequestsWith = 'restricted: members only';
      var asked = false;
      listed.onMessage = (_, message) {
        if (message.first == 'REQ') asked = true;
        return false;
      };
      relay.publish(await relayListOf(alice, [relay, listed]));
      relay.publish(await messageTo(alice, 'on the message relay'));

      final a = await open(identity: alice, dataKeys: [aliceData]);
      await _until(() => contentsOf(a).isNotEmpty);
      await _until(() => asked);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(a.chat.identityRelays, [relay.url]);
      expect(a.chat.messageRelayRefusals, isEmpty);
      expect(a.chat.servesIdentity(listed.url), isFalse);
    });

    test('a relay list published here is read at once', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      listed.publish(await messageTo(alice, 'elsewhere'));
      await _until(() => a.chat.servesIdentity(relay.url));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(contentsOf(a), isEmpty);

      await a.chat.useRelayList(await relayListOf(alice, [relay, listed]));
      await _until(() => contentsOf(a).isNotEmpty);
      expect(contentsOf(a), ['elsewhere']);
      expect(a.chat.identityRelays, [relay.url]);
      // it is only looked at
      expect(a.chat.servesIdentity(listed.url), isFalse);
    });
  });

  test('a rotation copies everything under the new key', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    a.chat.setDraft(conversation.id, 'a draft');
    await a.chat.send({bob.publicKey}, 'hello');
    await _until(() => _dataOf(relay, aliceData.publicKey).length == 2);

    final second = _factory.createWithNewKeyPair();
    await a.chat.copyTo(second);
    await _until(() => _dataOf(relay, second.publicKey).length == 2);

    final other = await open(identity: alice, dataKeys: [second]);
    await _until(
      () =>
          contentsOf(other).isNotEmpty &&
          other.chat.draft(conversation.id) == 'a draft',
    );
    expect(contentsOf(other), ['hello']);
  });

  test('a read marker reaches the other device', () async {
    final b = await open(identity: bob, dataKeys: [bobData]);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await b.chat.send({alice.publicKey}, 'ping');
    await _until(() => a.chat.conversations.isNotEmpty);
    final conversation = a.chat.conversations.single;
    expect(a.chat.unreadOf(conversation), 1);

    a.chat.markRead(conversation);
    expect(a.chat.unreadOf(conversation), 0);

    final other = await open(identity: alice, dataKeys: [aliceData]);
    await _until(
      () =>
          other.chat.conversations.isNotEmpty &&
          other.chat.unreadOf(other.chat.conversations.single) == 0,
    );
  });

  test('a blocked account is hidden, on the other device too', () async {
    final b = await open(identity: bob, dataKeys: [bobData]);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await b.chat.send({alice.publicKey}, 'ping');
    await _until(() => a.chat.conversations.isNotEmpty);
    final conversation = a.chat.conversations.single;

    a.chat.setBlocked(bob.publicKey, true);
    expect(a.chat.conversations, isEmpty);
    expect(a.chat.unreadOf(conversation), 0);

    final other = await open(identity: alice, dataKeys: [aliceData]);
    await _until(() => other.chat.isBlocked(bob.publicKey));
    expect(other.chat.conversations, isEmpty);

    // the list is state of the data key: the identity published nothing
    final byIdentity = relay.matchingEvents(Filter(authors: [alice.publicKey]));
    expect(byIdentity.map((event) => event.kind).toSet(), {10002, 10050});

    a.chat.setBlocked(bob.publicKey, false);
    expect(a.chat.conversations.single.id, conversation.id);
    await _until(() => other.chat.conversations.isNotEmpty);
  });

  test('a group keeps the messages of those who are not blocked', () async {
    final carol = _factory.createWithNewKeyPair();
    (await _relayLists(relay, carol)).forEach(relay.publish);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    final c = await open(
      identity: carol,
      dataKeys: [_factory.createWithNewKeyPair()],
    );
    await b.chat.send({alice.publicKey, carol.publicKey}, 'from bob');
    await c.chat.send({alice.publicKey, bob.publicKey}, 'from carol');
    await _until(
      () =>
          a.chat.conversations.isNotEmpty &&
          a.chat.conversations.single.messages.length == 2,
    );
    final group = a.chat.conversations.single;

    a.chat.setBlocked(bob.publicKey, true);
    expect(a.chat.messagesOf(group).map((m) => m.content), ['from carol']);
    expect(a.chat.lastOf(group)!.content, 'from carol');
    expect(a.chat.unreadOf(group), 1);
    expect(a.chat.conversations.single.id, group.id);

    a.chat.setBlocked(carol.publicKey, true);
    expect(a.chat.conversations, isEmpty);
  });

  test('the newest subject names a group, for every member', () async {
    final carol = _factory.createWithNewKeyPair();
    (await _relayLists(relay, carol)).forEach(relay.publish);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    final group = a.chat.conversationWith({bob.publicKey, carol.publicKey});
    expect(a.chat.subjectOf(group), isNull);

    await a.chat.setSubject(group, '  Trip to\nLisbon ');
    expect(a.chat.subjectOf(group), 'Trip to Lisbon');
    expect(
      group.last!.rumor.tags,
      contains(equals(['subject', 'Trip to Lisbon'])),
    );
    await _until(() => b.chat.conversations.isNotEmpty);
    final theirs = b.chat.conversations.single;
    expect(b.chat.subjectOf(theirs), 'Trip to Lisbon');

    // a message without the tag leaves the name
    await b.chat.send(theirs.othersThan(bob.publicKey), 'when?');
    await _until(() => group.messages.length == 2);
    expect(a.chat.subjectOf(group), 'Trip to Lisbon');

    await a.chat.setSubject(group, 'Trip to Lisbon');
    expect(group.messages, hasLength(2));

    // a message of this second, or its date could not tell it is the newest
    await Future<void>.delayed(const Duration(seconds: 1));
    await b.chat.setSubject(theirs, 'Lisbon');
    await _until(() => a.chat.subjectOf(group) == 'Lisbon');

    a.chat.setBlocked(bob.publicKey, true);
    expect(a.chat.subjectOf(group), 'Trip to Lisbon');
    a.chat.setBlocked(bob.publicKey, false);

    await Future<void>.delayed(const Duration(seconds: 1));
    await a.chat.setSubject(group, '');
    expect(a.chat.subjectOf(group), isNull);
    await _until(() => b.chat.subjectOf(theirs) == null);
  });

  test('a search finds conversations by their names and messages by their '
      'text', () async {
    final carol = _factory.createWithNewKeyPair();
    (await _relayLists(relay, carol)).forEach(relay.publish);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    final direct = a.chat.conversationWith({bob.publicKey});
    final group = a.chat.conversationWith({bob.publicKey, carol.publicKey});
    await a.chat.send({bob.publicKey}, 'Un café demain ?');
    await a.chat.setSubject(group, 'Trip to Lisbon');
    await b.chat.send({alice.publicKey}, 'no coffee for me');
    await _until(() => direct.messages.length == 2);

    SearchResults find(String text) => search(
      a.chat,
      SearchQuery(text),
      nameOf: (pubkey) => pubkey == bob.publicKey ? 'Bob Élan' : null,
    );

    expect(find('CAFE').messages.single.content, 'Un café demain ?');
    expect(find('CAFE').conversations, isEmpty);
    expect(find('coffee me').messages.single.sender, bob.publicKey);
    expect(find('elan bob').conversations.toSet(), {direct, group});
    expect(find('lisbon').conversations, [group]);
    // the message that names the group has nothing to read
    expect(find('lisbon').messages, isEmpty);
    expect(find(Npub(carol.publicKey).encode()).conversations, [group]);
    expect(find('o').messages.map((message) => message.content), [
      'no coffee for me',
    ]);
    expect(find(' ').isEmpty, isTrue);

    a.chat.setBlocked(bob.publicKey, true);
    expect(find('coffee').isEmpty, isTrue);
    expect(find('cafe').isEmpty, isTrue);
    expect(find('bob').conversations, [group]);
  });

  test('a subject does not name a conversation between two', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await a.chat.send({bob.publicKey}, 'hello', subject: 'Your bank');
    final conversation = a.chat.conversations.single;
    expect(conversation.last!.subject, 'Your bank');
    expect(a.chat.subjectOf(conversation), isNull);
  });

  test('a message with a timer expires on every wrap, seal and copy', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    a.chat.setDisappearAfter(conversation.id, 3600);
    expect(a.chat.disappearAfter(conversation.id), 3600);

    await a.chat.send({bob.publicKey}, 'for an hour');
    final sent = conversation.last!;
    expect(sent.expiresAt, sent.createdAt + 3600);
    expect(expirationOf(sent.rumor), isNull);

    await _until(
      () =>
          _wrapsFor(relay, bob.publicKey).isNotEmpty &&
          _dataOf(
            relay,
            aliceData.publicKey,
          ).any((wrap) => expirationOf(wrap) != null),
    );
    final forBob = _wrapsFor(relay, bob.publicKey).single;
    expect(expirationOf(forBob), sent.expiresAt);
    final opened = await GiftWrap(
      signer: () => bob,
      eventVerifier: Bip340EventVerifier(),
      signerFactory: _factory,
    ).fromGiftWrap(giftWrap: forBob);
    expect(expirationOf(opened.seal), sent.expiresAt);
    expect(opened.rumor.id, sent.id);

    final b = await open(identity: bob, dataKeys: [bobData]);
    await _until(() => b.chat.conversations.isNotEmpty);
    expect(b.chat.conversations.single.last!.expiresAt, sent.expiresAt);

    // the timer and the copy reach the other device of the sender
    final other = await open(identity: alice, dataKeys: [aliceData]);
    await _until(
      () =>
          other.chat.disappearAfter(conversation.id) == 3600 &&
          other.chat.conversations.isNotEmpty,
    );
    expect(other.chat.conversations.single.last!.expiresAt, sent.expiresAt);

    a.chat.setDisappearAfter(conversation.id, 0);
    await a.chat.send({bob.publicKey}, 'for good');
    expect(conversation.last!.expiresAt, isNull);
    await _until(() => other.chat.disappearAfter(conversation.id) == 0);
  });

  test('a message leaves both sides once its time is up', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    await a.chat.send({bob.publicKey}, 'stays');
    a.chat.setDisappearAfter(conversation.id, 4);
    await a.chat.send({bob.publicKey}, 'goes');
    await _until(
      () =>
          b.chat.conversations.isNotEmpty &&
          b.chat.conversations.single.messages.length == 2,
    );
    final theirs = b.chat.conversations.single;
    expect(b.chat.unreadOf(theirs), 2);

    await _until(
      () => conversation.messages.length == 1 && theirs.messages.length == 1,
    );
    expect(conversation.last!.content, 'stays');
    expect(theirs.last!.content, 'stays');
    expect(b.chat.unreadOf(theirs), 1);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(await b.chat.store.messages(), hasLength(1));
    expect(await b.chat.store.expirations(), isEmpty);
  });

  test('a message that expired while the app was closed is gone', () async {
    final store = newStore();
    final a = await open(identity: alice, dataKeys: [aliceData], store: store);
    final conversation = a.chat.conversationWith({bob.publicKey});
    a.chat.setDisappearAfter(conversation.id, 2);
    await a.chat.send({bob.publicKey}, 'short lived');
    expect(await a.chat.store.messages(), hasLength(1));
    await devices.removeLast().close();

    await Future<void>.delayed(const Duration(seconds: 3));
    final again = await open(
      identity: alice,
      dataKeys: [aliceData],
      store: store,
    );
    expect(again.chat.conversations, isEmpty);
    expect(await again.chat.store.messages(), isEmpty);
    expect(await again.chat.store.expirations(), isEmpty);
  });

  test('an expired wrap a relay still serves is ignored', () async {
    final past = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 60;
    final expired =
        await GiftWrap(
          signer: () => bob,
          eventVerifier: Bip340EventVerifier(),
          signerFactory: _factory,
        ).toGiftWrap(
          rumor: Nip01Event(
            pubkey: bob.publicKey,
            kind: kChatMessageKind,
            tags: [
              ['p', alice.publicKey],
            ],
            content: 'too late',
          ),
          recipientPubkey: alice.publicKey,
          additionalTags: [
            ['expiration', '$past'],
          ],
        );
    relay.publish(expired);

    final b = await open(identity: bob, dataKeys: [bobData]);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await b.chat.send({alice.publicKey}, 'on time');
    await _until(() => a.chat.conversations.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(a.chat.conversations.single.messages.map((m) => m.content), [
      'on time',
    ]);
  });

  test('the name of a group stays when its messages disappear', () async {
    final carol = _factory.createWithNewKeyPair();
    (await _relayLists(relay, carol)).forEach(relay.publish);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final group = a.chat.conversationWith({bob.publicKey, carol.publicKey});
    a.chat.setDisappearAfter(group.id, 3600);

    await a.chat.setSubject(group, 'Trip');
    await a.chat.send(group.othersThan(alice.publicKey), 'when?');
    expect(a.chat.subjectOf(group), 'Trip');
    expect(
      {for (final m in group.messages) m.content: m.expiresAt != null},
      {'': false, 'when?': true},
    );
  });

  Future<Nip01Event> wrapFrom(
    NostrSigner sender,
    String recipient, {
    required int kind,
    required List<List<String>> tags,
    String content = '',
  }) =>
      GiftWrap(
        signer: () => sender,
        eventVerifier: Bip340EventVerifier(),
        signerFactory: _factory,
      ).toGiftWrap(
        rumor: Nip01Event(
          pubkey: sender.publicKey,
          kind: kind,
          tags: tags,
          content: content,
        ),
        recipientPubkey: recipient,
      );

  test('a deleted message leaves both sides and the data relays', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    await a.chat.send({bob.publicKey}, 'stays');
    await _until(() => _dataOf(relay, aliceData.publicKey).length == 1);
    final kept = _dataOf(relay, aliceData.publicKey).single.id;
    await a.chat.send({bob.publicKey}, 'oops');
    await _until(() => _dataOf(relay, aliceData.publicKey).length == 2);
    final copy = _dataOf(
      relay,
      aliceData.publicKey,
    ).firstWhere((wrap) => wrap.id != kept).id;
    await _until(() => contentsOf(b).length == 2);

    await a.chat.deleteMessage(named(conversation, 'oops'));
    expect(contentsOf(a), ['stays']);
    await _until(() => contentsOf(b).length == 1);
    expect(contentsOf(b), ['stays']);
    expect(await a.chat.store.messages(), hasLength(1));
    expect((await a.chat.store.copies()).values.single, {
      aliceData.publicKey: kept,
    });

    // NIP-17: the request is one more wrap to the other
    await _until(() => _wrapsFor(relay, bob.publicKey).length == 3);
    expect(_wrapsFor(relay, alice.publicKey), isEmpty);
    // the data key takes its copy of the message off the relay
    await _until(() {
      final ids = _dataOf(relay, aliceData.publicKey).map((event) => event.id);
      return ids.length == 2 && !ids.contains(copy);
    });
    final deletions = relay.matchingEvents(
      Filter(kinds: [5], authors: [aliceData.publicKey]),
    );
    expect(deletions.single.tags, contains(equals(['e', copy])));
    await _until(() async => (await b.chat.store.messages()).length == 1);
  });

  test('a device that opens later does not show a deleted message', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    await a.chat.send({bob.publicKey}, 'stays');
    await a.chat.send({bob.publicKey}, 'oops');
    await a.chat.deleteMessage(named(conversation, 'oops'));
    await _until(
      () =>
          _wrapsFor(relay, bob.publicKey).length == 3 &&
          _dataOf(relay, aliceData.publicKey).length == 3,
    );

    final b = await open(identity: bob, dataKeys: [bobData]);
    final other = await open(
      identity: _factory.readOnly(alice.publicKey),
      dataKeys: [_factory.create((aliceData as Bip340Signer).privateKey!)],
    );
    await _until(
      () => contentsOf(b).isNotEmpty && contentsOf(other).isNotEmpty,
    );
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(contentsOf(b), ['stays']);
    expect(contentsOf(other), ['stays']);
  });

  test('a message deleted while the app was closed is gone', () async {
    final store = newStore();
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData], store: store);
    await a.chat.send({bob.publicKey}, 'oops');
    await _until(() async => (await b.chat.store.messages()).length == 1);
    await devices.removeLast().close();

    await a.chat.deleteMessage(a.chat.conversations.single.last!);
    await _until(() => _wrapsFor(relay, bob.publicKey).length == 2);
    final again = await open(identity: bob, dataKeys: [bobData], store: store);
    await _until(() => again.chat.conversations.isEmpty);
    await _until(() async => (await again.chat.store.messages()).isEmpty);
  });

  test('only its author takes a message back', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    await a.chat.send({bob.publicKey}, 'mine');
    await _until(() => contentsOf(b).isNotEmpty);
    final message = b.chat.conversations.single.last!;
    await expectLater(b.chat.deleteMessage(message), throwsArgumentError);

    relay.publish(
      await wrapFrom(
        bob,
        alice.publicKey,
        kind: kDeletionKind,
        tags: [
          ['p', alice.publicKey],
          ['e', message.id],
        ],
      ),
    );
    await b.chat.send({alice.publicKey}, 'after');
    await _until(() => contentsOf(a).length == 2);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(contentsOf(a), unorderedEquals(['mine', 'after']));
  });

  test('a deletion that comes first holds the message back', () async {
    final rumor = Nip01Event(
      pubkey: bob.publicKey,
      kind: kChatMessageKind,
      tags: [
        ['p', alice.publicKey],
      ],
      content: 'taken back',
    );
    relay.publish(
      await wrapFrom(
        bob,
        alice.publicKey,
        kind: kDeletionKind,
        tags: [
          ['p', alice.publicKey],
          ['e', rumor.id],
        ],
      ),
    );
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await _until(() async => (await a.chat.store.deletions()).isNotEmpty);

    final sender = GiftWrap(
      signer: () => bob,
      eventVerifier: Bip340EventVerifier(),
      signerFactory: _factory,
    );
    relay.publish(
      await sender.toGiftWrap(rumor: rumor, recipientPubkey: alice.publicKey),
    );
    final b = await open(identity: bob, dataKeys: [bobData]);
    await b.chat.send({alice.publicKey}, 'after');
    await _until(() => contentsOf(a).isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(contentsOf(a), ['after']);
  });

  test('the deletion of a message with a timer expires with it', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    a.chat.setDisappearAfter(conversation.id, 3600);
    await a.chat.send({bob.publicKey}, 'oops');
    final expiresAt = conversation.last!.expiresAt;

    await a.chat.deleteMessage(conversation.last!);
    await _until(() => _wrapsFor(relay, bob.publicKey).length == 2);
    expect(_wrapsFor(relay, bob.publicKey).map(expirationOf), [
      expiresAt,
      expiresAt,
    ]);
  });

  test('an edited message takes the place of the one it replaces', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    await a.chat.send({bob.publicKey}, 'helo');
    final before = conversation.last!;
    await _until(() => contentsOf(b).length == 1);
    final theirs = b.chat.conversations.single;
    b.chat.markRead(theirs);
    await _until(() => _dataOf(relay, aliceData.publicKey).length == 1);
    final copy = _dataOf(relay, aliceData.publicKey).single.id;

    await a.chat.editMessage(before, 'hello');
    final after = conversation.messages.single;
    expect(after.content, 'hello');
    expect(after.createdAt, before.createdAt);
    expect(after.id, isNot(before.id));
    expect(await a.chat.store.messages(), hasLength(1));

    await _until(() => contentsOf(b).join() == 'hello');
    expect(b.chat.unreadOf(theirs), 0);
    // one more message and its deletion, to the other and to the data key
    await _until(() => _wrapsFor(relay, bob.publicKey).length == 3);
    await _until(() {
      final ids = _dataOf(relay, aliceData.publicKey).map((event) => event.id);
      return ids.length == 2 && !ids.contains(copy);
    });

    final other = await open(
      identity: _factory.readOnly(alice.publicKey),
      dataKeys: [_factory.create((aliceData as Bip340Signer).privateKey!)],
    );
    await _until(() => contentsOf(other).isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(contentsOf(other), ['hello']);
  });

  test('an edited message keeps its name of the group and its timer', () async {
    final carol = _factory.createWithNewKeyPair();
    (await _relayLists(relay, carol)).forEach(relay.publish);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final others = {bob.publicKey, carol.publicKey};
    final group = a.chat.conversationWith(others);
    a.chat.setDisappearAfter(group.id, 3600);
    await a.chat.send(others, 'wen?', subject: 'Trip');
    final before = group.last!;

    await a.chat.editMessage(before, 'when?');
    final after = group.messages.single;
    expect(after.content, 'when?');
    expect(after.expiresAt, before.expiresAt);
    expect(a.chat.subjectOf(group), 'Trip');
    await _until(() => _wrapsFor(relay, carol.publicKey).length == 3);
    expect(_wrapsFor(relay, carol.publicKey).map(expirationOf).toSet(), {
      before.expiresAt,
    });
  });

  test('only a text of the user is edited', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    await a.chat.send({bob.publicKey}, 'mine');
    await _until(() => contentsOf(b).isNotEmpty);
    final message = b.chat.conversations.single.last!;
    await expectLater(b.chat.editMessage(message, 'x'), throwsArgumentError);

    await a.chat.editMessage(a.chat.conversations.single.last!, 'mine');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(_wrapsFor(relay, bob.publicKey), hasLength(1));
  });

  group('replies', () {
    // an answer that cites has the address of what it quotes in its content
    ChatMessage saying(
      _Device device,
      Conversation conversation,
      String text,
    ) =>
        conversation.messages.singleWhere((m) => device.chat.textOf(m) == text);

    test('a reply names the message it answers, for the other too', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'when?');
      await _until(() => contentsOf(b).isNotEmpty);
      final theirs = b.chat.conversations.single;
      final question = theirs.last!;
      expect(question.replyTo, isNull);
      expect(b.chat.repliedTo(question), isNull);

      await b.chat.send({alice.publicKey}, 'at noon', replyTo: question);
      final answer = saying(b, theirs, 'at noon');
      // NIP-17: an `e` tag names the message a kind 14 answers, and the
      // content is the text alone, or a client that reads both quotes twice
      expect(answer.rumor.tags, [
        ['p', alice.publicKey],
        ['e', question.id, '', 'reply'],
      ]);
      expect(answer.content, 'at noon');
      expect(b.chat.repliedTo(answer), same(question));

      await _until(() => contentsOf(a).length == 2);
      final mine = a.chat.conversations.single;
      expect(
        a.chat.repliedTo(saying(a, mine, 'at noon')),
        same(named(mine, 'when?')),
      );
      // a reply costs what a message costs
      expect(_wrapsFor(relay, alice.publicKey), hasLength(1));

      final later = await open(identity: bob, dataKeys: [bobData]);
      await _until(() => contentsOf(later).length == 2);
      final again = later.chat.conversations.single;
      expect(
        later.chat.repliedTo(saying(later, again, 'at noon'))?.content,
        'when?',
      );
    });

    test('a file answers a message as a text does', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'a photo?');
      await _until(() => contentsOf(b).isNotEmpty);
      final theirs = b.chat.conversations.single;
      final question = theirs.last!;

      await b.chat.sendFile(
        {alice.publicKey},
        Uint8List.fromList(List.generate(500, (i) => i % 251)),
        mimeType: 'image/png',
        replyTo: question,
      );
      final answer = theirs.messages.singleWhere((m) => m.file != null);
      expect(answer.rumor.tags.take(2), [
        ['p', alice.publicKey],
        ['e', question.id, '', 'reply'],
      ]);

      await _until(() => contentsOf(a).length == 2);
      final mine = a.chat.conversations.single;
      final received = mine.messages.singleWhere((m) => m.file != null);
      expect(a.chat.repliedTo(received)?.content, 'a photo?');
    });

    test('an edited reply still answers its message', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final conversation = a.chat.conversationWith({bob.publicKey});
      await a.chat.send({bob.publicKey}, 'first');
      final first = conversation.last!;
      await a.chat.send({bob.publicKey}, 'secnd', replyTo: first);

      final before = saying(a, conversation, 'secnd');
      await a.chat.editMessage(before, 'second');
      final after = saying(a, conversation, 'second');
      expect(a.chat.repliedTo(after), same(first));
      expect(after.content, 'second');
      expect(after.rumor.tags, before.rumor.tags);

      // the same text asks nothing of the identity
      await a.chat.editMessage(after, 'second');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(_wrapsFor(relay, bob.publicKey), hasLength(4));
    });

    test('a reply outlives the message it answers', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'oops');
      await _until(() => contentsOf(b).isNotEmpty);
      final theirs = b.chat.conversations.single;
      await b.chat.send({alice.publicKey}, 'what?', replyTo: theirs.last!);
      await _until(() => contentsOf(a).length == 2);
      final mine = a.chat.conversations.single;

      await a.chat.deleteMessage(named(mine, 'oops'));
      await _until(() => contentsOf(b).length == 1);
      for (final device in [a, b]) {
        final answer = device.chat.conversations.single.messages.single;
        expect(device.chat.textOf(answer), 'what?');
        expect(answer.replyTo, isNotNull);
        expect(device.chat.repliedTo(answer), isNull);
      }
    });

    test('a message of another conversation or of a blocked account is not '
        'quoted', () async {
      final carol = _factory.createWithNewKeyPair();
      (await _relayLists(relay, carol)).forEach(relay.publish);
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({bob.publicKey}, 'between us');
      final secret = a.chat.conversations.single.last!;
      await expectLater(
        a.chat.send({carol.publicKey}, 'x', replyTo: secret),
        throwsArgumentError,
      );
      await expectLater(
        a.chat.sendFile(
          {carol.publicKey},
          Uint8List(8),
          mimeType: 'image/png',
          replyTo: secret,
        ),
        throwsArgumentError,
      );
      expect(contentsOf(a), ['between us']);

      // anyone can name an id
      relay.publish(
        await wrapFrom(
          carol,
          alice.publicKey,
          kind: kChatMessageKind,
          tags: [
            ['p', alice.publicKey],
            ['e', secret.id],
          ],
          content: 'I know',
        ),
      );
      await _until(() => contentsOf(a).length == 2);
      final theirs = a.chat.conversationWith({carol.publicKey});
      expect(theirs.last!.replyTo, secret.id);
      expect(a.chat.repliedTo(theirs.last!), isNull);

      await a.chat.send({carol.publicKey}, 'so?', replyTo: theirs.last!);
      final answer = saying(a, theirs, 'so?');
      expect(a.chat.repliedTo(answer)?.content, 'I know');
      a.chat.setBlocked(carol.publicKey, true);
      expect(a.chat.repliedTo(answer), isNull);
    });

    test('a message that cites another one of its conversation quotes '
        'it', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({bob.publicKey}, 'when?');
      final conversation = a.chat.conversations.single;
      final question = conversation.last!;
      Future<ChatMessage> fromBob(String content, [List<String>? tag]) async {
        relay.publish(
          await wrapFrom(
            bob,
            alice.publicKey,
            kind: kChatMessageKind,
            tags: [
              ['p', alice.publicKey],
              ?tag,
            ],
            content: content,
          ),
        );
        await _until(
          () => conversation.messages.any((m) => m.content == content),
        );
        return named(conversation, content);
      }

      // NIP-21, as a client that quotes writes it in the text
      final address = Nevent(
        eventId: question.id,
        relays: const ['wss://relay.test'],
        author: alice.publicKey,
        kind: kChatMessageKind,
      ).uri;
      final answer = await fromBob('$address\n\nat noon');
      expect(answer.replyTo, isNull);
      expect(a.chat.repliedTo(answer), same(question));
      expect(a.chat.textOf(answer), 'at noon');
      expect(answer.content, startsWith('nostr:nevent1'));

      final tagged = await fromBob('or later', ['q', question.id, '', '']);
      expect(a.chat.repliedTo(tagged), same(question));
      expect(a.chat.textOf(tagged), 'or later');

      // what is not a message of the conversation stays an address
      final note = Note('f' * 64).uri;
      final shared = await fromBob('read $note');
      expect(a.chat.repliedTo(shared), isNull);
      expect(a.chat.textOf(shared), 'read $note');
      final both = await fromBob('${Note(question.id).uri} like $note');
      expect(a.chat.repliedTo(both), same(question));
      expect(a.chat.textOf(both), 'like $note');

      // an edit keeps the address the user does not see, here on a message
      // the user sent from a client that cites
      relay.publish(
        await wrapFrom(
          alice,
          alice.publicKey,
          kind: kChatMessageKind,
          tags: [
            ['p', bob.publicKey],
          ],
          content: '${Note(answer.id).uri}\n\nto late',
        ),
      );
      await _until(() => conversation.messages.length == 6);
      final mine = saying(a, conversation, 'to late');
      await a.chat.editMessage(mine, 'too late');
      final edited = saying(a, conversation, 'too late');
      expect(edited.content, '${Note(answer.id).uri}\n\ntoo late');
      expect(a.chat.repliedTo(edited), same(answer));
    });

    test('the tag marked as the reply is the one a message answers', () {
      final ids = [for (final char in 'abc'.split('')) char * 64];
      String? replyToOf(List<List<String>> tags) => ChatMessage.fromRumor(
        Nip01Event(
          pubkey: alice.publicKey,
          kind: kChatMessageKind,
          tags: [
            ['p', bob.publicKey],
            ...tags,
          ],
          content: '',
        ),
      ).replyTo;

      expect(replyToOf([]), isNull);
      // NIP-17, on a kind 14 and on a kind 15
      expect(
        replyToOf([
          ['e', ids[0], 'wss://relay.test'],
        ]),
        ids[0],
      );
      expect(
        replyToOf([
          ['e', ids[0], '', 'reply'],
        ]),
        ids[0],
      );
      // NIP-10: the root, then the parent, marked or by their place
      expect(
        replyToOf([
          ['e', ids[0], '', 'root'],
          ['e', ids[1], '', 'reply'],
          ['e', ids[2], '', 'mention'],
        ]),
        ids[1],
      );
      expect(
        replyToOf([
          ['e', ids[1], '', 'reply'],
          ['e', ids[0], '', 'root'],
        ]),
        ids[1],
      );
      expect(
        replyToOf([
          ['e', ids[0]],
          ['e', ids[1]],
        ]),
        ids[1],
      );
      expect(
        replyToOf([
          ['e', ids[0], '', 'root'],
        ]),
        ids[0],
      );
      expect(
        replyToOf([
          ['e', ids[2], '', 'mention'],
          ['q', ids[1]],
        ]),
        isNull,
      );
    });
  });

  group('deliveries', () {
    late NostrSigner carol;
    late MockRelay hers;

    setUp(() {
      carol = _factory.createWithNewKeyPair();
      hers = MockRelay();
    });

    tearDown(() => hers.stop());

    Future<void> carolListsHerRelay() async {
      for (final list in await _relayLists(hers, carol)) {
        relay.publish(list);
      }
    }

    test('a message to someone without message relays is not sent, until they '
        'have some', () async {
      await hers.start();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final conversation = a.chat.conversationWith({carol.publicKey});
      expect(a.chat.canReach(conversation), isTrue);

      await a.chat.findMessageRelays({carol.publicKey});
      expect(a.chat.unreachableIn(conversation), {carol.publicKey});
      expect(a.chat.canReach(conversation), isFalse);

      await a.chat.send({carol.publicKey}, 'hello');
      final sent = conversation.last!;
      Map<String, DeliveryState> missed() => a.chat.deliveries.of(sent.id);
      await _until(() => missed()[carol.publicKey] == DeliveryState.failed);
      await a.chat.sendAgain(sent);
      expect(missed(), {carol.publicKey: DeliveryState.failed});
      expect(_wrapsFor(relay, carol.publicKey), isEmpty);

      // the answer that she has none is younger than the fetchers trust
      await carolListsHerRelay();
      await a.chat.sendAgain(sent);
      await _until(() => missed().isEmpty);
      expect(_wrapsFor(hers, carol.publicKey), hasLength(1));
      expect(a.chat.canReach(conversation), isTrue);
    });

    test('a group tells who a message did not reach', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final others = {bob.publicKey, carol.publicKey};
      final conversation = a.chat.conversationWith(others);
      await a.chat.findMessageRelays(others);
      expect(a.chat.unreachableIn(conversation), {carol.publicKey});
      expect(a.chat.canReach(conversation), isTrue);

      await a.chat.send(others, 'hello both');
      final sent = conversation.last!;
      await _until(() => _wrapsFor(relay, bob.publicKey).isNotEmpty);
      await _until(
        () => mapEquals(a.chat.deliveries.of(sent.id), {
          carol.publicKey: DeliveryState.failed,
        }),
      );
    });

    test('a message a relay refused is sent again as it was', () async {
      await hers.start();
      hers.rejectEventsWith = 'blocked: not today';
      await carolListsHerRelay();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({carol.publicKey}, 'hello');
      final sent = a.chat.conversations.single.last!;
      Map<String, DeliveryState> missed() => a.chat.deliveries.of(sent.id);
      await _until(() => missed()[carol.publicKey] == DeliveryState.failed);
      final wrapId = a.chat.deliveries.wrapOf(sent.id, carol.publicKey);

      hers.rejectEventsWith = null;
      await a.chat.sendAgain(sent);
      await _until(() => missed().isEmpty);
      expect(_wrapsFor(hers, carol.publicKey).single.id, wrapId);
    });

    test('a relay that wants senders to authenticate takes a message, and does '
        'not learn who sent it', () async {
      await hers.start();
      hers.requireAuthForEvents = true;
      await carolListsHerRelay();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({carol.publicKey}, 'hello');
      await a.chat.send({carol.publicKey}, 'still there?');
      await _until(() => _wrapsFor(hers, carol.publicKey).length == 2);

      final senders = [
        for (final message in hers.received('AUTH'))
          Nip01Event.fromJson(message[1] as Map).pubkey,
      ];
      expect(
        senders,
        unorderedEquals([
          for (final wrap in _wrapsFor(hers, carol.publicKey)) wrap.pubkey,
        ]),
      );
      expect(senders, isNot(contains(alice.publicKey)));
    });

    test('a message whose key is gone is wrapped again', () async {
      await hers.start();
      hers.rejectEventsWith = 'blocked: not today';
      await carolListsHerRelay();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      a.chat.setDisappearAfter(
        a.chat.conversationWith({carol.publicKey}).id,
        const Duration(days: 1).inSeconds,
      );
      await a.chat.send({carol.publicKey}, 'hello');
      final sent = a.chat.conversationWith({carol.publicKey}).last!;
      Map<String, DeliveryState> missed() => a.chat.deliveries.of(sent.id);
      await _until(() => missed()[carol.publicKey] == DeliveryState.failed);
      final wrapId = a.chat.deliveries.wrapOf(sent.id, carol.publicKey);

      hers
        ..rejectEventsWith = null
        ..requireAuthForEvents = true;
      await a.chat.sendAgain(sent);
      await _until(() => missed().isEmpty);
      expect(_wrapsFor(hers, carol.publicKey).single.id, isNot(wrapId));
      expect(await a.queue.get(wrapId!, account: alice.publicKey), isNull);
    });

    test('a message waits for a relay that does not answer', () async {
      await carolListsHerRelay();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({carol.publicKey}, 'hello');
      final sent = a.chat.conversations.single.last!;
      Map<String, DeliveryState> missed() => a.chat.deliveries.of(sent.id);
      expect(missed(), {carol.publicKey: DeliveryState.sending});
      await _until(() => missed()[carol.publicKey] == DeliveryState.waiting);

      await hers.start();
      await a.chat.sendAgain(sent);
      await _until(() => missed().isEmpty);
      expect(_wrapsFor(hers, carol.publicKey), hasLength(1));
    });

    test('someone stays reachable while no relay tells', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      relay.answerRequests = false;
      await a.chat.findMessageRelays({carol.publicKey});
      expect(
        a.chat.canReach(a.chat.conversationWith({carol.publicKey})),
        isTrue,
      );
    });

    test('a message that was not sent says so at the next launch, and is '
        'wrapped again once the queue dropped it', () async {
      await hers.start();
      final store = SqliteLocalStore.inMemory();
      final first = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      await first.chat.send({carol.publicKey}, 'hello');
      await first.chat.send({bob.publicKey}, 'hello bob');
      await _until(() => _wrapsFor(relay, bob.publicKey).isNotEmpty);
      await _until(
        () async => (await store.readAll(Tables.deliveries)).length == 1,
      );
      devices.remove(first);
      await first.close();

      // its queue is a new one, empty
      final second = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      final sent = second.chat
          .conversationWith({carol.publicKey})
          .messages
          .single;
      Map<String, DeliveryState> missed() => second.chat.deliveries.of(sent.id);
      await _until(() => missed()[carol.publicKey] == DeliveryState.failed);

      await carolListsHerRelay();
      await second.chat.sendAgain(sent);
      await _until(() => missed().isEmpty);
      expect(_wrapsFor(hers, carol.publicKey), hasLength(1));
      expect(await store.readAll(Tables.deliveries), isEmpty);

      final c = await open(
        identity: carol,
        dataKeys: [_factory.createWithNewKeyPair()],
      );
      await _until(() => c.chat.conversations.isNotEmpty);
      expect(c.chat.conversations.single.last!.id, sent.id);
    });

    test('a deleted message is not followed any more', () async {
      final store = SqliteLocalStore.inMemory();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      await a.chat.send({carol.publicKey}, 'hello');
      final sent = a.chat.conversations.single.last!;
      await _until(
        () =>
            a.chat.deliveries.of(sent.id)[carol.publicKey] ==
            DeliveryState.failed,
      );
      await a.chat.deleteMessage(sent);
      expect(a.chat.deliveries.of(sent.id), isEmpty);
      expect(await store.readAll(Tables.deliveries), isEmpty);
    });
  });

  group('reactions', () {
    Map<String, Set<String>> reactionsOf(_Device device) {
      final conversation = device.chat.conversations.singleOrNull;
      final message = conversation?.last;
      return message == null ? const {} : device.chat.reactionsOf(message);
    }

    test('a reaction reaches the other, and the copy the data key', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'hello');
      await _until(() => contentsOf(b).isNotEmpty);
      final message = b.chat.conversations.single.last!;

      await b.chat.toggleReaction(message, '👍');
      expect(reactionsOf(b), {
        '👍': {bob.publicKey},
      });
      await _until(() => reactionsOf(a).isNotEmpty);
      expect(reactionsOf(a), {
        '👍': {bob.publicKey},
      });
      expect(a.chat.unreadOf(a.chat.conversations.single), 0);

      // NIP-25: a kind 7 that names the message and its author
      final rumor = (await b.chat.store.reactions()).single;
      expect(rumor.kind, kReactionKind);
      expect(rumor.pubkey, bob.publicKey);
      expect(rumor.tags, [
        ['p', alice.publicKey],
        ['e', message.id, '', alice.publicKey],
        ['k', '$kChatMessageKind'],
      ]);
      await _until(() => _dataOf(relay, bobData.publicKey).isNotEmpty);
      expect(_wrapsFor(relay, alice.publicKey), hasLength(1));
      expect(_dataOf(relay, bobData.publicKey), hasLength(1));
      expect(_wrapsFor(relay, bob.publicKey), hasLength(1));

      final later = await open(identity: bob, dataKeys: [bobData]);
      await _until(() => reactionsOf(later).isNotEmpty);
      expect(reactionsOf(later), {
        '👍': {bob.publicKey},
      });
    });

    test(
      'a reaction taken back leaves both sides and the data relays',
      () async {
        final store = newStore();
        final a = await open(identity: alice, dataKeys: [aliceData]);
        final b = await open(identity: bob, dataKeys: [bobData], store: store);
        await a.chat.send({bob.publicKey}, 'hello');
        await _until(() => contentsOf(b).isNotEmpty);
        final message = b.chat.conversations.single.last!;
        await b.chat.toggleReaction(message, '❤️');
        await b.chat.toggleReaction(message, '👍');
        await _until(() => reactionsOf(a).length == 2);
        await _until(() => _dataOf(relay, bobData.publicKey).length == 2);
        final heart = (await b.chat.store.reactions()).singleWhere(
          (rumor) => rumor.content == '❤️',
        );
        final copy = (await b.chat.store
            .copies())[heart.id]![bobData.publicKey];

        await b.chat.toggleReaction(message, '❤️');
        expect(reactionsOf(b).keys, ['👍']);
        await _until(() => reactionsOf(a).length == 1);
        expect(reactionsOf(a).keys, ['👍']);
        expect(contentsOf(a), ['hello']);
        expect(await b.chat.store.reactions(), hasLength(1));
        expect((await b.chat.store.copies()).keys, isNot(contains(heart.id)));
        await _until(() async => (await a.chat.store.reactions()).length == 1);
        // the data key takes its copy of the reaction off the relay
        await _until(() {
          final ids = _dataOf(
            relay,
            bobData.publicKey,
          ).map((event) => event.id);
          return ids.length == 2 && !ids.contains(copy);
        });

        await devices.removeLast().close();
        final again = await open(
          identity: bob,
          dataKeys: [bobData],
          store: store,
        );
        expect(reactionsOf(again).keys, ['👍']);
      },
    );

    test('a reaction that comes before its message waits for it', () async {
      final rumor = Nip01Event(
        pubkey: bob.publicKey,
        kind: kChatMessageKind,
        tags: [
          ['p', alice.publicKey],
        ],
        content: 'late',
      );
      relay.publish(
        await wrapFrom(
          bob,
          alice.publicKey,
          kind: kReactionKind,
          tags: [
            ['e', rumor.id],
          ],
          content: '🙏',
        ),
      );
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await _until(() async => (await a.chat.store.reactions()).isNotEmpty);
      expect(a.chat.conversations, isEmpty);

      final sender = GiftWrap(
        signer: () => bob,
        eventVerifier: Bip340EventVerifier(),
        signerFactory: _factory,
      );
      relay.publish(
        await sender.toGiftWrap(rumor: rumor, recipientPubkey: alice.publicKey),
      );
      await _until(() => a.chat.conversations.isNotEmpty);
      expect(reactionsOf(a), {
        '🙏': {bob.publicKey},
      });
    });

    test('only a member who is not blocked reacts, once per emoji', () async {
      final mallory = _factory.createWithNewKeyPair();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({bob.publicKey}, 'hello');
      final message = a.chat.conversations.single.last!;
      final named = [
        ['e', message.id],
      ];
      for (final (sender, content) in [
        (mallory, '👎'),
        // NIP-25: a like
        (bob, '+'),
        (bob, '👍'),
      ]) {
        relay.publish(
          await wrapFrom(
            sender,
            alice.publicKey,
            kind: kReactionKind,
            tags: named,
            content: content,
          ),
        );
      }
      await _until(() async => (await a.chat.store.reactions()).length == 3);
      expect(reactionsOf(a), {
        '👍': {bob.publicKey},
      });

      await a.chat.toggleReaction(message, '👍');
      expect(reactionsOf(a), {
        '👍': {bob.publicKey, alice.publicKey},
      });
      // the author of the message is the last p, here the user
      expect(
        (await a.chat.store.reactions())
            .singleWhere((rumor) => rumor.pubkey == alice.publicKey)
            .tags
            .where((tag) => tag[0] == 'p'),
        [
          ['p', bob.publicKey],
          ['p', alice.publicKey],
        ],
      );
      a.chat.setBlocked(bob.publicKey, true);
      expect(a.chat.reactionsOf(message), {
        '👍': {alice.publicKey},
      });
    });

    test('the reactions to a deleted message leave with it', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'oops');
      await _until(() => contentsOf(b).isNotEmpty);
      await b.chat.toggleReaction(b.chat.conversations.single.last!, '😂');
      await _until(() => reactionsOf(a).isNotEmpty);
      await _until(() => _dataOf(relay, bobData.publicKey).length == 1);

      await a.chat.deleteMessage(a.chat.conversations.single.last!);
      expect(await a.chat.store.reactions(), isEmpty);
      await _until(() async => (await b.chat.store.reactions()).isEmpty);
      expect(await b.chat.store.copies(), isEmpty);
      await _until(() => _dataOf(relay, bobData.publicKey).isEmpty);
    });

    test('a reaction to a message with a timer expires with it', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      final conversation = a.chat.conversationWith({bob.publicKey});
      a.chat.setDisappearAfter(conversation.id, 3600);
      await a.chat.send({bob.publicKey}, 'for an hour');
      final expiresAt = conversation.last!.expiresAt;
      await _until(() => contentsOf(b).isNotEmpty);

      await b.chat.toggleReaction(b.chat.conversations.single.last!, '👍');
      await _until(
        () =>
            _wrapsFor(relay, alice.publicKey).isNotEmpty &&
            _dataOf(relay, bobData.publicKey).isNotEmpty,
      );
      expect(expirationOf(_wrapsFor(relay, alice.publicKey).single), expiresAt);
      expect(
        expirationOf(_dataOf(relay, bobData.publicKey).single),
        greaterThanOrEqualTo(expiresAt!),
      );
      expect(expirationOf((await b.chat.store.reactions()).single), isNull);
    });
  });

  test('a report is a kind 1984 signed by the identity', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await a.chat.report(bob.publicKey, ReportType.spam, details: 'ads');

    List<Nip01Event> reports() => relay.matchingEvents(
      Filter(kinds: [kReportKind], authors: [alice.publicKey]),
    );
    await _until(() => reports().isNotEmpty);
    expect(reports().single.tags, [
      ['p', bob.publicKey, 'spam'],
    ]);
    expect(reports().single.content, 'ads');
  });

  group('files', () {
    final photo = Uint8List.fromList(List.generate(5000, (i) => i % 251));

    Future<Nip01Event> serverList(NostrSigner user, List<String> servers) =>
        user.sign(
          Nip01Event(
            pubkey: user.publicKey,
            kind: 10063,
            tags: [
              for (final server in servers) ['server', server],
            ],
            content: '',
          ),
        );

    test('a file is uploaded encrypted, by a key made for it', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);

      await a.chat.sendFile(
        {bob.publicKey},
        photo,
        mimeType: 'image/png',
        width: 40,
        height: 30,
      );

      await _until(() => b.chat.conversations.isNotEmpty);
      final received = b.chat.conversations.single.last!;
      final file = received.file!;
      expect(received.rumor.kind, kFileMessageKind);
      expect(received.sender, alice.publicKey);
      expect(file.mimeType, 'image/png');
      expect((file.width, file.height), (40, 30));
      expect(file.url, '$_serverOne/${file.sha256}');
      expect(file.fallbacks, ['$_serverTwo/${file.sha256}']);
      expect(await b.chat.openFile(received), photo);

      final stored = blossom.blobs[_serverOne]![file.sha256]!;
      expect(stored.length, photo.length + 16);
      expect(stored.sublist(0, photo.length), isNot(photo));
      expect(file.size, stored.length);
      expect(
        blossom.uploaders[file.sha256],
        isNot(anyOf(alice.publicKey, aliceData.publicKey)),
      );
    });

    test('another device opens a sent file with the data key alone', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.sendFile({bob.publicKey}, photo, mimeType: 'image/png');
      expect(a.chat.openedFile(a.chat.conversations.single.last!), photo);

      final other = await open(identity: alice, dataKeys: [aliceData]);
      await _until(() => other.chat.conversations.isNotEmpty);
      final copy = other.chat.conversations.single.last!;
      expect(other.chat.openedFile(copy), isNull);
      expect(await other.chat.openFile(copy), photo);
      expect(_wrapsFor(relay, alice.publicKey), isEmpty);
    });

    test('a file goes to the Blossom servers the identity lists', () async {
      relay.publish(await serverList(alice, [_serverTwo]));
      final a = await open(identity: alice, dataKeys: [aliceData]);

      await a.chat.sendFile({bob.publicKey}, photo, mimeType: 'image/png');

      final file = a.chat.conversations.single.last!.file!;
      expect(file.url, '$_serverTwo/${file.sha256}');
      expect(file.fallbacks, isEmpty);
      expect(blossom.blobs[_serverOne], isEmpty);
    });

    test('a file no server took is not sent', () async {
      blossom.refusing.addAll([_serverOne, _serverTwo]);
      final a = await open(identity: alice, dataKeys: [aliceData]);

      await expectLater(
        a.chat.sendFile({bob.publicKey}, photo, mimeType: 'image/png'),
        throwsA(
          isA<ChatFileException>()
              .having((e) => e.problem, 'problem', ChatFileProblem.notUploaded)
              .having((e) => e.details, 'details', contains('not on the list')),
        ),
      );
      expect(a.chat.conversations, isEmpty);
      expect(_wrapsFor(relay, bob.publicKey), isEmpty);
    });

    test('a file over the limit is refused before it is read', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await expectLater(
        a.chat.sendFile(
          {bob.publicKey},
          Uint8List(kMaxFileBytes + 1),
          mimeType: 'application/pdf',
        ),
        throwsA(
          isA<ChatFileException>().having(
            (e) => e.problem,
            'problem',
            ChatFileProblem.tooLarge,
          ),
        ),
      );
      expect(blossom.blobs[_serverOne], isEmpty);
    });

    test('a file a server swapped does not open', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.sendFile({bob.publicKey}, photo, mimeType: 'image/png');
      await _until(() => b.chat.conversations.isNotEmpty);
      final received = b.chat.conversations.single.last!;

      final hash = received.file!.sha256!;
      for (final server in [_serverOne, _serverTwo]) {
        blossom.blobs[server]![hash] = Uint8List(photo.length + 16);
      }
      await expectLater(
        b.chat.openFile(received),
        throwsA(isA<ChatFileException>()),
      );
      expect(b.chat.openedFile(received), isNull);
    });

    test('a file that left its url is read from another server', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.sendFile({bob.publicKey}, photo, mimeType: 'image/png');
      await _until(() => b.chat.conversations.isNotEmpty);
      final received = b.chat.conversations.single.last!;

      blossom.blobs[_serverOne]!.clear();
      expect(await b.chat.openFile(received), photo);
    });

    test('a file from another client opens, its key in base64', () async {
      final key = Uint8List.fromList(List.generate(32, (i) => i));
      final nonce = Uint8List.fromList(List.generate(16, (i) => 255 - i));
      final encrypted = await aesGcm(
        encrypt: true,
        data: photo,
        key: key,
        nonce: nonce,
      );
      final hash = '${sha256.convert(encrypted)}';
      blossom.blobs[_serverTwo]![hash] = encrypted;
      final wrap =
          await GiftWrap(
            signer: () => bob,
            eventVerifier: Bip340EventVerifier(),
            signerFactory: _factory,
          ).toGiftWrap(
            rumor: Nip01Event(
              pubkey: bob.publicKey,
              kind: kFileMessageKind,
              tags: [
                ['p', alice.publicKey],
                ['file-type', 'application/pdf'],
                ['encryption-algorithm', 'aes-gcm'],
                ['decryption-key', base64.encode(key)],
                ['decryption-nonce', base64.encode(nonce)],
                ['x', hash],
              ],
              content: '$_serverTwo/$hash.pdf',
            ),
            recipientPubkey: alice.publicKey,
          );
      relay.publish(wrap);

      final a = await open(identity: alice, dataKeys: [aliceData]);
      await _until(() => a.chat.conversations.isNotEmpty);
      final received = a.chat.conversations.single.last!;
      expect(received.file!.isPdf, isTrue);
      expect(await a.chat.openFile(received), photo);
    });

    test('a file with an algorithm iolite does not have stays a link', () {
      final message = ChatMessage.fromRumor(
        Nip01Event(
          pubkey: bob.publicKey,
          kind: kFileMessageKind,
          tags: [
            ['p', alice.publicKey],
            ['file-type', 'image/png'],
            ['encryption-algorithm', 'chacha20'],
            ['decryption-key', '00' * 32],
            ['decryption-nonce', '00' * 12],
          ],
          content: 'https://example.com/file',
        ),
      );
      expect(message.file, isNull);
      expect(message.content, 'https://example.com/file');
    });

    test('the file of a message that disappeared leaves its servers', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final conversation = a.chat.conversationWith({bob.publicKey});
      a.chat.setDisappearAfter(conversation.id, 2);

      await a.chat.sendFile({bob.publicKey}, photo, mimeType: 'image/png');
      final sent = conversation.last!;
      expect(blossom.blobs[_serverOne], isNotEmpty);
      expect(blossom.blobs[_serverTwo], isNotEmpty);

      await _until(() => conversation.messages.isEmpty);
      expect(a.chat.openedFile(sent), isNull);
      await _until(
        () =>
            blossom.blobs[_serverOne]!.isEmpty &&
            blossom.blobs[_serverTwo]!.isEmpty,
      );
    });

    test('the file of a deleted message leaves its servers', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final conversation = a.chat.conversationWith({bob.publicKey});
      await a.chat.sendFile({bob.publicKey}, photo, mimeType: 'image/png');
      final sent = conversation.last!;
      expect(blossom.blobs[_serverOne], isNotEmpty);

      await expectLater(a.chat.editMessage(sent, 'x'), throwsArgumentError);
      await a.chat.deleteMessage(sent);
      expect(conversation.messages, isEmpty);
      expect(a.chat.openedFile(sent), isNull);
      await _until(
        () =>
            blossom.blobs[_serverOne]!.isEmpty &&
            blossom.blobs[_serverTwo]!.isEmpty,
      );
    });
  });

  group('files kept and sent for their readers', () {
    final photo = Uint8List.fromList(List.generate(5000, (i) => i % 251));
    final other = Uint8List.fromList(List.generate(3000, (i) => i % 97));

    Future<void> receiveFilesOn(NostrSigner user, String server) async =>
        relay.publish(
          await user.sign(
            Nip01Event(
              pubkey: user.publicKey,
              kind: kInboxServersKind,
              tags: [
                ['server', server],
              ],
              content: '',
            ),
          ),
        );

    setUp(() {
      blossom = FakeBlossom([_serverOne, _serverTwo, _serverOfIolite]);
    });

    test('an opened file stays on the device, and leaves with its '
        'message', () async {
      final store = newStore();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      var b = await open(identity: bob, dataKeys: [bobData], store: store);
      await a.chat.sendFile({bob.publicKey}, photo, mimeType: 'image/png');
      await _until(() => b.chat.conversations.isNotEmpty);
      expect(await b.chat.openFile(b.chat.conversations.single.last!), photo);
      await devices.removeLast().close();

      for (final blobs in blossom.blobs.values) {
        blobs.clear();
      }
      blossom.requests.clear();
      b = await open(identity: bob, dataKeys: [bobData], store: store);
      final received = b.chat.conversations.single.last!;
      expect(b.chat.openedFile(received), isNull);
      expect(await b.chat.openFile(received), photo);
      expect(blossom.requests, isEmpty);

      await a.chat.deleteMessage(a.chat.conversations.single.last!);
      await _until(() => b.chat.conversations.isEmpty);
      await _until(() async => (await store.readAll(Tables.files)).isEmpty);
    });

    test('without servers of its own, a file goes to the one of iolite, by a '
        'key made for it, then to the others when it refuses', () async {
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        fileServer: _serverOfIolite,
      );
      final conversation = a.chat.conversationWith({bob.publicKey});
      await a.chat.sendFile({bob.publicKey}, photo, mimeType: 'image/png');
      final first = conversation.last!.file!;
      expect(first.url, '$_serverOfIolite/${first.sha256}');
      expect(first.fallbacks, isEmpty);
      expect(
        blossom.uploaders[first.sha256],
        isNot(anyOf(alice.publicKey, aliceData.publicKey)),
      );

      blossom.refusing.add(_serverOfIolite);
      await a.chat.sendFile({bob.publicKey}, other, mimeType: 'image/png');
      final second = conversation.messages
          .singleWhere((m) => m.file!.sha256 != first.sha256)
          .file!;
      expect(second.url, '$_serverOne/${second.sha256}');
      expect(second.fallbacks, ['$_serverTwo/${second.sha256}']);
    });

    test('between two people, a file goes to the inbox servers of the '
        'recipient, for them and the other devices of the sender', () async {
      blossom = FakeBlossom([_serverOne, _serverTwo, _inboxOfBob]);
      await receiveFilesOn(bob, _inboxOfBob);
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);

      await a.chat.sendFile({bob.publicKey}, photo, mimeType: 'image/png');
      await a.chat.sendFile({bob.publicKey}, other, mimeType: 'image/png');
      final file = a.chat.conversations.single.messages.first.file!;
      expect(file.url, '$_inboxOfBob/${file.sha256}');
      expect(blossom.blobs[_serverOne], isEmpty);
      expect(blossom.readers[_inboxOfBob]![file.sha256], hasLength(2));
      final anyone = await blossom.client.get(Uri.parse(file.url));
      expect(anyone.statusCode, 404);

      await _until(
        () => b.chat.conversations.firstOrNull?.messages.length == 2,
      );
      final received = b.chat.conversations.single.messages;
      expect(
        {for (final m in received) await b.chat.openFile(m)},
        {photo, other},
      );
      final asBob = {
        for (final event in blossom.authorizations)
          if (event['pubkey'] == bob.publicKey) event['id']: event,
      };
      expect(asBob, hasLength(1), reason: 'one token reads every file');
      final token = [
        for (final tag in asBob.values.single['tags']! as List)
          (tag as List).first,
      ];
      expect(token, containsAll(['t', 'server', 'expiration']));
      expect(token, isNot(contains('x')));

      final again = await open(identity: alice, dataKeys: [aliceData]);
      await _until(
        () => again.chat.conversations.firstOrNull?.messages.length == 2,
      );
      final copies = again.chat.conversations.single.messages;
      expect(
        {for (final m in copies) await again.chat.openFile(m)},
        {photo, other},
      );
    });

    test('a file for a group goes by link', () async {
      blossom = FakeBlossom([_serverOne, _serverTwo, _inboxOfBob]);
      await receiveFilesOn(bob, _inboxOfBob);
      final carol = _factory.createWithNewKeyPair();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.sendFile(
        {bob.publicKey, carol.publicKey},
        photo,
        mimeType: 'image/png',
      );
      final file = a.chat.conversations.single.last!.file!;
      expect(file.url, '$_serverOne/${file.sha256}');
      expect(blossom.blobs[_inboxOfBob], isEmpty);
    });

    test('another device deletes a file with the key made for it', () async {
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        fileServer: _serverOfIolite,
      );
      await a.chat.sendFile({bob.publicKey}, photo, mimeType: 'image/png');
      expect(blossom.blobs[_serverOfIolite], isNotEmpty);

      final again = await open(identity: alice, dataKeys: [aliceData]);
      await _until(() => again.chat.conversations.isNotEmpty);
      await again.chat.deleteMessage(again.chat.conversations.single.last!);
      await _until(() => blossom.blobs[_serverOfIolite]!.isEmpty);
    });
  });

  group('copies of what the identity opened', () {
    void forgetMessages() =>
        relay.events.removeWhere((e) => e.kind == GiftWrap.kGiftWrapEventKind);

    List<Nip01Event> copiesOf(String dataPubkey) => [
      for (final event in _dataOf(relay, dataPubkey))
        if (event.kind == kDataRecordKind) event,
    ];

    test('a new device reads them once the message relays forgot', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(
        identity: bob,
        dataKeys: [bobData],
        copyWait: Duration.zero,
      );
      await a.chat.send({bob.publicKey}, 'hello bob');
      await _until(() => b.chat.conversations.isNotEmpty);
      final received = b.chat.conversations.single.last!;
      await b.chat.toggleReaction(received, '👍');
      await a.chat.toggleReaction(a.chat.conversations.single.last!, '🎉');
      await _until(() => copiesOf(bobData.publicKey).length == 3);
      expect(_wrapsFor(relay, bob.publicKey), isNotEmpty);

      forgetMessages();
      final later = await open(identity: bob, dataKeys: [bobData]);
      await _until(() => later.chat.conversations.isNotEmpty);
      final copy = later.chat.conversations.single.last!;
      expect(copy.content, 'hello bob');
      expect(copy.sender, alice.publicKey);
      await _until(() => later.chat.reactionsOf(copy).length == 2);
    });

    test('two devices that copy one message at once leave one copy', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final one = await open(
        identity: bob,
        dataKeys: [bobData],
        copyWait: Duration.zero,
      );
      final two = await open(
        identity: bob,
        dataKeys: [bobData],
        copyWait: Duration.zero,
      );
      await a.chat.send({bob.publicKey}, 'twice opened');
      await _until(
        () =>
            one.chat.conversations.isNotEmpty &&
            two.chat.conversations.isNotEmpty,
      );
      await _until(() => copiesOf(bobData.publicKey).isNotEmpty);
      await Future<void>.delayed(const Duration(seconds: 6));
      expect(copiesOf(bobData.publicKey), hasLength(1));
    });

    test('a message its sender takes back leaves them', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(
        identity: bob,
        dataKeys: [bobData],
        copyWait: Duration.zero,
      );
      await a.chat.send({bob.publicKey}, 'oops');
      await _until(() => copiesOf(bobData.publicKey).length == 1);

      await a.chat.deleteMessage(a.chat.conversations.single.last!);
      await _until(() => b.chat.conversations.isEmpty);
      final copied = copiesOf(bobData.publicKey);
      await _until(() => copiesOf(bobData.publicKey).length == 1);
      expect(copiesOf(bobData.publicKey), isNot(contains(copied.first)));

      forgetMessages();
      final later = await open(identity: bob, dataKeys: [bobData]);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(later.chat.conversations, isEmpty);
    });

    test('a message removed for oneself leaves them', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(
        identity: bob,
        dataKeys: [bobData],
        copyWait: Duration.zero,
      );
      await a.chat.send({bob.publicKey}, 'not for long');
      await _until(() => copiesOf(bobData.publicKey).length == 1);
      final copy = copiesOf(bobData.publicKey).single;

      await b.chat.removeConversation(b.chat.conversations.single);
      await _until(() => !copiesOf(bobData.publicKey).contains(copy));

      forgetMessages();
      final later = await open(identity: bob, dataKeys: [bobData]);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(later.chat.conversations, isEmpty);
    });
  });

  group('removed for oneself', () {
    List<Nip01Event> deletionsBy(NostrSigner signer) => relay.matchingEvents(
      Filter(kinds: [kDeletionKind], authors: [signer.publicKey]),
    );

    test('a received message leaves the devices and the relays of who removes '
        'it, and nobody is told', () async {
      final store = newStore();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData], store: store);
      final other = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'keep');
      await a.chat.send({bob.publicKey}, 'remove');
      await _until(() => contentsOf(b).length == 2);
      await _until(() => contentsOf(other).length == 2);
      final wraps = _wrapsFor(relay, bob.publicKey);
      expect(wraps, hasLength(2));

      await b.chat.removeMessages([
        named(b.chat.conversations.single, 'remove').id,
      ]);
      expect(contentsOf(b), ['keep']);
      await _until(() => contentsOf(other).length == 1);
      expect(contentsOf(other), ['keep']);
      await _until(() => _wrapsFor(relay, bob.publicKey).length == 1);
      final deletion = deletionsBy(bob).single;
      expect(wraps.map((wrap) => wrap.id), contains(deletion.getFirstTag('e')));
      expect(deletion.getFirstTag('k'), '1059');

      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(contentsOf(a), hasLength(2));
      expect(_wrapsFor(relay, alice.publicKey), isEmpty);

      // a relay that kept the wrap changes nothing
      wraps.forEach(relay.events.add);
      await devices.removeAt(1).close();
      final again = await open(
        identity: bob,
        dataKeys: [bobData],
        store: store,
      );
      final late = await open(identity: bob, dataKeys: [bobData]);
      await _until(() => contentsOf(late).isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(contentsOf(again), ['keep']);
      expect(contentsOf(late), ['keep']);
    });

    test('a conversation leaves with all there is in it, and comes back with '
        'a new message', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      final other = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'theirs');
      await _until(() => contentsOf(b).isNotEmpty);
      final conversation = b.chat.conversations.single;
      await b.chat.sendFile(
        {alice.publicKey},
        Uint8List.fromList(List.generate(100, (i) => i)),
        mimeType: 'application/pdf',
      );
      await b.chat.toggleReaction(conversation.messages.first, '\u{1F44D}');
      b.chat.setDraft(conversation.id, 'a draft');
      await _until(() => contentsOf(a).length == 2);
      await _until(() => contentsOf(other).length == 2);

      await b.chat.removeConversation(conversation);
      expect(b.chat.conversations, isEmpty);
      expect(b.chat.draft(conversation.id), isEmpty);
      await _until(() => other.chat.conversations.isEmpty);
      await _until(() => _wrapsFor(relay, bob.publicKey).isEmpty);
      // the identity signs once, however many they are
      expect(deletionsBy(bob), hasLength(1));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(contentsOf(a), hasLength(2));
      expect(blossom.blobs[_serverOne], isNotEmpty);

      await a.chat.send({bob.publicKey}, 'still there?');
      await _until(() => contentsOf(b).isNotEmpty);
      expect(contentsOf(b), ['still there?']);
      expect(b.chat.isRequest(b.chat.conversations.single), isFalse);
    });

    test(
      'notes to oneself leave with their files, which nobody else has',
      () async {
        final a = await open(identity: alice, dataKeys: [aliceData]);
        final other = await open(identity: alice, dataKeys: [aliceData]);
        // the same words in the same second would be the message just removed
        Future<void> sendNotes(String text) async {
          await a.chat.send({alice.publicKey}, text);
          await a.chat.sendFile(
            {alice.publicKey},
            Uint8List.fromList(List.generate(100, (i) => i)),
            mimeType: 'application/pdf',
          );
          await _until(() => contentsOf(other).length == 2);
          expect(blossom.blobs[_serverOne], isNotEmpty);
        }

        await sendNotes('a note');
        final notes = a.chat.conversations.single;
        // the two may have the same second, and then either is the last
        await a.chat.deleteMessage(
          notes.messages.singleWhere((message) => message.file != null),
        );
        await _until(() => blossom.blobs[_serverOne]!.isEmpty);
        await _until(() => contentsOf(other).length == 1);

        await a.chat.removeConversation(notes);
        await _until(() => other.chat.conversations.isEmpty);

        await sendNotes('another note');
        await a.chat.removeConversation(a.chat.conversations.single);
        await _until(() => other.chat.conversations.isEmpty);
        await _until(() => blossom.blobs[_serverOne]!.isEmpty);
      },
    );

    test('an identity that refuses leaves the message where it is', () async {
      final identity = MoodySigner(bob);
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: identity, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'hello');
      await _until(() => contentsOf(b).isNotEmpty);
      identity.refuses = true;
      await expectLater(
        b.chat.removeMessages([b.chat.conversations.single.last!.id]),
        throwsA(isA<SignerRequestRejectedException>()),
      );
      expect(contentsOf(b), ['hello']);
      expect(_wrapsFor(relay, bob.publicKey), hasLength(1));
    });
  });

  test(
    'a message the signer did not open is opened at the next launch',
    () async {
      final store = newStore();
      final identity = MoodySigner(bob)..refuses = true;
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(
        identity: identity,
        dataKeys: [bobData],
        store: store,
      );
      await a.chat.send({bob.publicKey}, 'hello');
      await _until(() async => (await b.chat.store.unopened()).isNotEmpty);
      expect(contentsOf(b), isEmpty);
      await devices.removeLast().close();

      // the relay is not asked for it again
      relay.events.removeWhere(
        (event) => event.kind == GiftWrap.kGiftWrapEventKind,
      );
      identity.refuses = false;
      final again = await open(
        identity: identity,
        dataKeys: [bobData],
        store: store,
      );
      await _until(() => contentsOf(again).isNotEmpty);
      await _until(() async => (await again.chat.store.unopened()).isEmpty);
    },
  );

  test('what is opened stays out of the cache of the signers', () async {
    final cache = _SpyCache();
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(
      identity: CachedNostrSigner(bob, cache: cache),
      dataKeys: [bobData],
    );
    await a.chat.send({bob.publicKey}, 'hello');
    await _until(() => contentsOf(b).isNotEmpty);
    expect(cache.saved, isEmpty);
  });

  group('requests', () {
    test('a stranger is one until the user answers', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'hello');
      await _until(() => contentsOf(b).isNotEmpty);
      final conversation = b.chat.conversations.single;
      expect(b.chat.isRequest(conversation), isTrue);
      expect(a.chat.isRequest(a.chat.conversations.single), isFalse);

      await b.chat.send({alice.publicKey}, 'hi');
      expect(b.chat.isRequest(conversation), isFalse);
    });

    test('accepting one tells the other devices, and nobody else', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      final other = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'hello');
      await _until(() => contentsOf(b).isNotEmpty);
      await _until(() => contentsOf(other).isNotEmpty);
      expect(other.chat.isRequest(other.chat.conversations.single), isTrue);

      b.chat.accept(b.chat.conversations.single);
      expect(b.chat.isRequest(b.chat.conversations.single), isFalse);
      await _until(
        () => !other.chat.isRequest(other.chat.conversations.single),
      );
      expect(_wrapsFor(relay, alice.publicKey), isEmpty);
    });

    test('who the user follows or talks to is no stranger', () async {
      final carol = _factory.createWithNewKeyPair();
      final dave = _factory.createWithNewKeyPair();
      for (final someone in [carol, dave]) {
        for (final list in await _relayLists(relay, someone)) {
          relay.publish(list);
        }
      }
      relay.publish(
        await bob.sign(
          Nip01Event(
            pubkey: bob.publicKey,
            kind: kFollowListKind,
            tags: [
              ['p', carol.publicKey],
            ],
            content: '',
          ),
        ),
      );
      final store = newStore();
      final b = await open(identity: bob, dataKeys: [bobData], store: store);
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final c = await open(
        identity: carol,
        dataKeys: [_factory.createWithNewKeyPair()],
      );
      final d = await open(
        identity: dave,
        dataKeys: [_factory.createWithNewKeyPair()],
      );
      await b.chat.send({alice.publicKey}, 'hello alice');
      await c.chat.send({bob.publicKey}, 'hello from carol');
      await d.chat.send({bob.publicKey}, 'hello from dave');
      await a.chat.send({bob.publicKey, dave.publicKey}, 'a group');
      await _until(() => contentsOf(b).length == 4);
      await _until(() async => (await b.chat.store.follows()).isNotEmpty);
      List<String> requestsOf(_Device device) => [
        for (final conversation in device.chat.conversations)
          if (device.chat.isRequest(conversation)) conversation.last!.content,
      ];
      expect(requestsOf(b), ['hello from dave']);

      // at the next launch, before any relay answers
      await devices.removeAt(0).close();
      relay.answerRequests = false;
      final again = await open(
        identity: bob,
        dataKeys: [bobData],
        store: store,
      );
      expect(requestsOf(again), ['hello from dave']);
      relay.answerRequests = true;
    });

    test('all of them go at once, for one signature of the identity', () async {
      final senders = [
        alice,
        _factory.createWithNewKeyPair(),
        _factory.createWithNewKeyPair(),
      ];
      final b = await open(identity: bob, dataKeys: [bobData]);
      final other = await open(identity: bob, dataKeys: [bobData]);
      for (final sender in senders) {
        for (final list in await _relayLists(relay, sender)) {
          relay.publish(list);
        }
        final device = await open(
          identity: sender,
          dataKeys: [_factory.createWithNewKeyPair()],
        );
        await device.chat.send({bob.publicKey}, 'hello');
      }
      await _until(() => contentsOf(b).length == 3);
      await _until(() => contentsOf(other).length == 3);
      b.chat.accept(b.chat.conversationWith({alice.publicKey}));
      await b.chat.removeConversations(
        b.chat.conversations.where(b.chat.isRequest).toList(),
      );
      expect(b.chat.conversations.single.othersThan(bob.publicKey), [
        alice.publicKey,
      ]);
      await _until(() => other.chat.conversations.length == 1);
      await _until(() => _wrapsFor(relay, bob.publicKey).length == 1);
      expect(
        relay.events.where(
          (event) => event.kind == 5 && event.pubkey == bob.publicKey,
        ),
        hasLength(1),
      );
    });

    test('a conversation stays accepted once the messages of the user '
        'disappeared', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'hello');
      await _until(() => contentsOf(b).isNotEmpty);
      final conversation = b.chat.conversations.single;
      b.chat.setDisappearAfter(conversation.id, 1);
      await b.chat.send({alice.publicKey}, 'for a second');
      await _until(() => contentsOf(b).length == 1);
      expect(contentsOf(b), ['hello']);
      expect(b.chat.isRequest(conversation), isFalse);
    });
  });

  group('files that wait', () {
    final photo = Uint8List.fromList(List.generate(500, (i) => i % 251));

    test('one no server answers for is sent at the next launch', () async {
      final store = newStore();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      blossom.isDown = true;
      await a.chat.sendFile(
        {bob.publicKey},
        photo,
        mimeType: 'image/png',
        width: 4,
        height: 3,
      );
      final conversation = a.chat.conversations.single;
      expect(conversation.messages, isEmpty);
      final waiting = a.chat.pendingFilesOf(conversation).single;
      expect(waiting.refusal, isNull);
      expect(waiting.file.mimeType, 'image/png');
      expect(_wrapsFor(relay, bob.publicKey), isEmpty);
      await devices.removeLast().close();

      blossom.isDown = false;
      final again = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      await _until(
        () => again.chat.conversations.firstOrNull?.last?.file != null,
      );
      final sent = again.chat.conversations.single.last!;
      expect(
        again.chat.pendingFilesOf(again.chat.conversations.single),
        isEmpty,
      );
      expect((sent.file!.width, sent.file!.height), (4, 3));
      expect(await again.chat.openFile(sent), photo);
      expect(await store.readAll(Tables.pendingFiles), isEmpty);
      expect(await store.readAll(Tables.pendingBlobs), isEmpty);
      await _until(() => _wrapsFor(relay, bob.publicKey).length == 1);
    });

    test('one the user gives up on is not sent', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      blossom.isDown = true;
      await a.chat.sendFile({bob.publicKey}, photo, mimeType: 'image/png');
      final conversation = a.chat.conversations.single;
      await a.chat.cancelFile(a.chat.pendingFilesOf(conversation).single);
      expect(a.chat.conversations, isEmpty);
      expect(await a.chat.store.pendingFiles(newKey: () => ""), isEmpty);
    });

    test('one every server refuses since says why, until it is tried '
        'again', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      blossom.isDown = true;
      await a.chat.sendFile({bob.publicKey}, photo, mimeType: 'image/png');
      final conversation = a.chat.conversations.single;
      final waiting = a.chat.pendingFilesOf(conversation).single;

      blossom
        ..isDown = false
        ..refusing.addAll([_serverOne, _serverTwo]);
      await a.chat.retryFile(waiting);
      expect(
        waiting.refusal,
        isA<ChatFileException>().having(
          (e) => e.details,
          'details',
          contains('not on the list'),
        ),
      );
      expect(a.chat.pendingFilesOf(conversation), [waiting]);

      blossom.refusing.clear();
      await a.chat.retryFile(waiting);
      expect(a.chat.pendingFilesOf(conversation), isEmpty);
      expect(conversation.last!.file, isNotNull);
    });
  });

  group('without a network at launch', () {
    Future<void> writesTo(NostrSigner recipient) async {
      final wrap =
          await GiftWrap(
            signer: () => bob,
            eventVerifier: Bip340EventVerifier(),
            signerFactory: _factory,
          ).toGiftWrap(
            rumor: Nip01Event(
              pubkey: bob.publicKey,
              kind: kChatMessageKind,
              tags: [
                ['p', recipient.publicKey],
              ],
              content: 'are you there?',
            ),
            recipientPubkey: recipient.publicKey,
          );
      relay.publish(wrap);
    }

    test('what comes is received once it is back', () async {
      await relay.stop();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      expect(a.chat.identityRelays, isEmpty);
      await relay.start();
      await writesTo(alice);
      a.chat.reconnect();
      await _until(() => contentsOf(a).length == 1);
      expect(a.chat.hasDmRelays, isTrue);
    });

    test('the message relays of the last launch are used', () async {
      final store = newStore();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      expect(a.chat.identityRelays, [relay.url]);
      await a.close();
      devices.remove(a);

      await relay.stop();
      final again = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      expect(again.chat.identityRelays, [relay.url]);
      await relay.start();
      await writesTo(alice);
      await _until(() => contentsOf(again).length == 1);
    });
  });

  group('a long history', () {
    const day = 24 * 60 * 60;
    final start = DateTime.utc(2026).millisecondsSinceEpoch ~/ 1000;

    Nip01Event text(
      NostrSigner from,
      NostrSigner to,
      int at, {
      String? content,
      List<List<String>> tags = const [],
    }) => Nip01Event(
      pubkey: from.publicKey,
      kind: kChatMessageKind,
      tags: [
        ['p', to.publicKey],
        ...tags,
      ],
      content: content ?? 'message $at',
      createdAt: start + at * 60,
    );

    /// A store as iolite wrote it before messages had headers.
    Future<LocalStore> storeWith(Iterable<Nip01Event> rumors) async {
      final store = newStore();
      await store.write(Tables.messages, {
        for (final rumor in rumors) rumor.id: rumor.toJsonString(),
      });
      return store;
    }

    Future<_Device> openWith(Iterable<Nip01Event> rumors) async => open(
      identity: alice,
      dataKeys: [aliceData],
      dataRelays: const [],
      store: await storeWith(rumors),
    );

    test('only its latest messages are read, and the rest a page at a '
        'time', () async {
      final a = await openWith([
        for (var at = 0; at < 700; at++) text(bob, alice, at),
      ]);
      final conversation = a.chat.conversations.single;
      expect(conversation.headers, hasLength(700));
      expect(conversation.messages, hasLength(500));
      expect(conversation.messages.first.content, 'message 200');
      expect(a.chat.lastOf(conversation)!.content, 'message 699');
      expect(a.chat.unreadOf(conversation), 700);

      await a.chat.readOlder(conversation);
      expect(conversation.messages, hasLength(550));
      expect(conversation.messages.first.content, 'message 150');

      await a.chat.readBackTo(conversation, conversation.headers[3].id);
      expect(conversation.messages.first.content, 'message 0');
      expect(conversation.isWhole, isTrue);
      expect(
        [for (final message in conversation.messages) message.id],
        [for (final header in conversation.headers) header.id],
      );
    });

    test('a conversation left long ago still shows its last message, and '
        'whether the user wrote there', () async {
      final carol = _factory.createWithNewKeyPair();
      final a = await openWith([
        text(alice, carol, 0, content: 'first'),
        text(carol, alice, 1, content: 'last'),
        for (var at = 0; at < 600; at++) text(bob, alice, at + day),
      ]);
      final [recent, old] = a.chat.conversations;
      expect(a.chat.lastOf(old)!.content, 'last');
      expect(old.messages, hasLength(1));
      expect(a.chat.isRequest(old), isFalse);
      expect(a.chat.isRequest(recent), isTrue);
    });

    test('a search reads what was not', () async {
      final a = await openWith([
        text(bob, alice, 0, content: 'the needle'),
        for (var at = 1; at < 600; at++) text(bob, alice, at),
      ]);
      final query = SearchQuery('needle');
      SearchResults found(List<ChatMessage> older) =>
          search(a.chat, query, nameOf: (_) => null, older: older);
      expect(found(const []).messages, isEmpty);

      final older = [
        await for (final some in searchOlder(a.chat, query)) ...some,
      ];
      expect(found(older).messages.single.content, 'the needle');
      // it was not brought back in memory
      expect(a.chat.conversations.single.messages, hasLength(500));

      a.chat.setBlocked(bob.publicKey, true);
      expect(found(older).messages, isEmpty);
    });

    test('an answer quotes a message that is further back', () async {
      final question = text(bob, alice, 0, content: 'how are you?');
      final a = await openWith([
        question,
        for (var at = 1; at < 600; at++) text(bob, alice, at),
        text(
          alice,
          bob,
          day,
          content: 'fine',
          tags: [
            ['e', question.id, '', 'reply'],
          ],
        ),
      ]);
      final conversation = a.chat.conversations.single;
      final answer = conversation.last!;
      expect(a.chat.isRead(question.id), isFalse);
      expect(a.chat.repliedTo(answer)!.content, 'how are you?');
    });

    test('an older message that comes in waits to be read, and is in its '
        'place', () async {
      final a = await openWith([
        for (var at = 1; at < 600; at++) text(bob, alice, at),
      ]);
      final conversation = a.chat.conversations.single;
      final wrap =
          await GiftWrap(
            signer: () => bob,
            eventVerifier: Bip340EventVerifier(),
            signerFactory: _factory,
          ).toGiftWrap(
            rumor: text(bob, alice, 0, content: 'the first'),
            recipientPubkey: alice.publicKey,
          );
      relay.publish(wrap);
      await _until(() => conversation.headers.length == 600);
      expect(conversation.messages, hasLength(500));
      await a.chat.readBackTo(conversation, conversation.headers.first.id);
      expect(conversation.messages.first.content, 'the first');
    });

    test('a deletion reaches a message that was not read, and the one before '
        'the last shows when all that was read is gone', () async {
      final rumors = [for (var at = 0; at < 510; at++) text(bob, alice, at)];
      final a = await openWith(rumors);
      final conversation = a.chat.conversations.single;
      await a.chat.removeMessages([rumors.first.id]);
      expect(conversation.headers, hasLength(509));
      expect(await a.chat.store.messages(), hasLength(509));

      await a.chat.removeMessages([
        for (final message in conversation.messages) message.id,
      ]);
      expect(conversation.headers, hasLength(9));
      expect(a.chat.lastOf(conversation)!.content, 'message 9');
    });

    test('blocking who wrote last in a group shows the one before', () async {
      final carol = _factory.createWithNewKeyPair();
      Nip01Event inGroup(NostrSigner from, NostrSigner other, int at) => text(
        from,
        alice,
        at,
        tags: [
          ['p', other.publicKey],
        ],
      );
      final a = await openWith([
        inGroup(carol, bob, 0),
        for (var at = 1; at < 600; at++) inGroup(bob, carol, at),
      ]);
      final group = a.chat.conversations.single;
      a.chat.setBlocked(bob.publicKey, true);
      await _until(() => a.chat.lastOf(group) != null);
      expect(a.chat.lastOf(group)!.content, 'message 0');
      expect(a.chat.unreadOf(group), 1);
    });

    test('a rotation copies what was not read too', () async {
      final store = await storeWith([
        for (var at = 0; at < 520; at++) text(alice, bob, at),
      ]);
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      await _until(() => _dataOf(relay, aliceData.publicKey).length == 520);
      expect(a.chat.conversations.single.messages, hasLength(500));
    });
  });

  test('without a reachable data key the device cannot write', () async {
    final a = await open(
      identity: alice,
      dataKeys: [],
      list: DataKeyList(
        keys: [DataKey(pubkey: aliceData.publicKey, scope: kDmScope)],
      ),
    );
    expect(a.chat.canWrite, isFalse);
    expect(a.chat.unreachableKeys.single.pubkey, aliceData.publicKey);
    expect(() => a.chat.send({bob.publicKey}, 'x'), throwsStateError);
    expect(() => a.chat.setBlocked(bob.publicKey, true), throwsStateError);
    expect(() => a.chat.setDisappearAfter('any', 60), throwsStateError);
  });
}
