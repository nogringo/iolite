import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/chat_store.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';
import 'package:iolite/src/data_keys/data_signers.dart';
import 'package:iolite/src/signers/signer_codec.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

const _factory = Bip340SignerFactory();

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

Future<_Device> _device(
  MockRelay relay, {
  required NostrSigner identity,
  required List<NostrSigner> dataKeys,
  DataKeyList? list,
  LocalStore? store,
}) async {
  final relayManager = RelayManager(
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
  final queue = PublishQueue.withDostr(
    relayManager,
    store: MemoryPublishQueueStore(),
    relayListFn: fetcherUrlListFn(
      nip65: nip65,
      dmRelays: dmRelays,
      blossomServers: BlossomServersFetcher(reqs: reqs, nip65Fetcher: nip65),
    ),
  )..start();
  final chat = ChatService(
    identity: identity,
    dataSigners: signers,
    giftWrap: GiftWrap(
      signer: () => identity,
      eventVerifier: Bip340EventVerifier(),
      signerFactory: _factory,
    ),
    reqs: reqs,
    queue: queue,
    dmRelaysFetcher: dmRelays,
    store: ChatStore(store ?? SqliteLocalStore.inMemory()),
    list:
        list ??
        DataKeyList(
          keys: [
            for (final key in dataKeys)
              DataKey(pubkey: key.publicKey, scope: kDmScope),
          ],
          relays: [relay.url],
        ),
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

Future<void> _until(bool Function() condition) async {
  final waited = Stopwatch()..start();
  while (!condition()) {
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

void main() {
  late MockRelay relay;
  late NostrSigner alice, aliceData, bob, bobData;
  final devices = <_Device>[];

  Future<_Device> open({
    required NostrSigner identity,
    required List<NostrSigner> dataKeys,
    DataKeyList? list,
    LocalStore? store,
  }) async {
    final device = await _device(
      relay,
      identity: identity,
      dataKeys: dataKeys,
      list: list,
      store: store,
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
    await relay.stop();
  });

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

      await _until(() => _wrapsFor(relay, aliceData.publicKey).isNotEmpty);
      expect(_wrapsFor(relay, bob.publicKey), hasLength(1));
      expect(_wrapsFor(relay, aliceData.publicKey), hasLength(1));
      expect(_wrapsFor(relay, alice.publicKey), isEmpty);
    },
  );

  test('another device reads the sent copy with the data key alone', () async {
    final first = await open(identity: alice, dataKeys: [aliceData]);
    await first.chat.send({bob.publicKey}, 'from my phone');
    await _until(() => _wrapsFor(relay, aliceData.publicKey).isNotEmpty);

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
    await _until(() => _wrapsFor(relay, second.publicKey).isNotEmpty);
    expect(_wrapsFor(relay, aliceData.publicKey), hasLength(1));
    expect(_wrapsFor(relay, second.publicKey), hasLength(1));
  });

  test('a wrap to the data key that no data key sealed is dropped', () async {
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
    await _until(() => _wrapsFor(relay, aliceData.publicKey).length == 2);
    await Future<void>.delayed(const Duration(milliseconds: 500));

    final contents = [
      for (final conversation in a.chat.conversations)
        for (final message in conversation.messages) message.content,
    ];
    expect(contents, ['real']);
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

  test('a newer draft deletes the wrap of the older one', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final conversation = a.chat.conversationWith({bob.publicKey});

    a.chat.setDraft(conversation.id, 'first');
    await _until(() => _wrapsFor(relay, aliceData.publicKey).length == 1);
    final firstWrap = _wrapsFor(relay, aliceData.publicKey).single.id;

    a.chat.setDraft(conversation.id, 'second');
    await _until(() {
      final wraps = _wrapsFor(relay, aliceData.publicKey);
      return wraps.length == 1 && wraps.single.id != firstWrap;
    });

    final deletions = relay.matchingEvents(
      Filter(kinds: [5], authors: [aliceData.publicKey]),
    );
    expect(deletions.single.tags, contains(equals(['e', firstWrap])));

    final other = await open(identity: alice, dataKeys: [aliceData]);
    await _until(() => other.chat.draft(conversation.id) == 'second');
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

  test('a subject does not name a conversation between two', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await a.chat.send({bob.publicKey}, 'hello', subject: 'Your bank');
    final conversation = a.chat.conversations.single;
    expect(conversation.last!.subject, 'Your bank');
    expect(a.chat.subjectOf(conversation), isNull);
  });

  test('a message with a timer expires on every wrap and seal', () async {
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
          _wrapsFor(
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
    final store = SqliteLocalStore.inMemory();
    addTearDown(store.close);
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

  test('without a reachable data key the device cannot write', () async {
    final a = await open(
      identity: alice,
      dataKeys: [],
      list: DataKeyList(
        keys: [DataKey(pubkey: aliceData.publicKey, scope: kDmScope)],
        relays: [relay.url],
      ),
    );
    expect(a.chat.canWrite, isFalse);
    expect(a.chat.unreachableKeys.single.pubkey, aliceData.publicKey);
    expect(() => a.chat.send({bob.publicKey}, 'x'), throwsStateError);
    expect(() => a.chat.setBlocked(bob.publicKey, true), throwsStateError);
    expect(() => a.chat.setDisappearAfter('any', 60), throwsStateError);
  });
}
