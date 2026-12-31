import 'dart:async';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip13/dostr_nip13.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/chat_store.dart';
import 'package:iolite/src/chat/file_servers.dart';
import 'package:iolite/src/chat/message_relays.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/chat/wrap_keys.dart';
import 'package:iolite/src/data_keys/data_events.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';
import 'package:iolite/src/data_keys/data_signers.dart';
import 'package:iolite/src/delays.dart';
import 'package:iolite/src/event_cache.dart';
import 'package:iolite/src/signers/signer_codec.dart';
import 'package:iolite/src/storage/local_publish_queue_store.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

import 'fake_blossom.dart';
import 'quick_delays.dart';

const _factory = Bip340SignerFactory();
const serverOne = 'https://blossom.one.test';
const serverTwo = 'https://blossom.two.test';

/// Offered beyond the first two, and there once it is in [blossom].
const serverThree = 'https://blossom.three.test';

class Device {
  final RelayManager relayManager;
  final PublishQueue queue;
  final ChatService chat;

  Device(this.relayManager, this.queue, this.chat);

  Future<void> close() async {
    await chat.close();
    await queue.dispose();
    await relayManager.dispose();
  }
}

Future<List<Nip01Event>> relayListsOf(
  MockRelay relay,
  NostrSigner user,
) async => [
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

Future<void> until(FutureOr<bool> Function() condition) async {
  final waited = Stopwatch()..start();
  while (!await condition()) {
    if (waited.elapsed > const Duration(seconds: 15)) {
      fail('condition not met after 15 seconds');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

List<Nip01Event> wrapsFor(MockRelay relay, String pubkey) =>
    relay.matchingEvents(
      Filter(kinds: [GiftWrap.kGiftWrapEventKind], pTags: [pubkey]),
    );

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

/// What the data key [pubkey] keeps on [relay].
List<Nip01Event> dataOf(MockRelay relay, String pubkey) => relay.matchingEvents(
  Filter(kinds: [kDataRecordKind, kDataStateKind], authors: [pubkey]),
);

/// Has [relay] refuse the gift wraps with less than [bits] of work (NIP-13).
void askForWork(MockRelay relay, int bits) =>
    relay.onMessage = (client, message) {
      if (message.first != 'EVENT') return false;
      final event = Nip01Event.fromJson(message[1] as Map);
      if (event.kind != GiftWrap.kGiftWrapEventKind ||
          Nip13.meetsMinimum(event, bits, requireCommitment: true)) {
        return false;
      }
      client.send(['OK', event.id, false, 'pow: $bits bits are required']);
      return true;
    };

late MockRelay relay;
late FakeBlossom blossom;
late NostrSigner alice, aliceData, bob, bobData;
final devices = <Device>[];
final stores = <LocalStore>[];

/// Closed once the devices that write to it are.
LocalStore newStore() {
  final store = SqliteLocalStore.inMemory();
  stores.add(store);
  return store;
}

Future<Device> open({
  required NostrSigner identity,
  required List<NostrSigner> dataKeys,
  DataKeyList? list,
  LocalStore? store,
  List<RelayUrl>? dataRelays,
  String? fileServer,
  Duration copyWait = const Duration(minutes: 1),
  Delays delays = quickDelays,
  int wrapWork = 0,
  LocalStore? outgoing,
  bool retriesQuickly = false,
}) async {
  outgoing ??= SqliteLocalStore.inMemory();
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
    store: LocalPublishQueueStore(outgoing),
    publishTimeout: retriesQuickly ? quickRetry * 5 : quickPublish,
    tickInterval: retriesQuickly ? quickRetry : const Duration(seconds: 30),
    initialBackoff: retriesQuickly ? quickRetry : const Duration(seconds: 5),
    maxBackoff: retriesQuickly ? quickRetry : const Duration(minutes: 30),
    onlineSignal: retriesQuickly ? Stream.value(true) : null,
    relayListFn: withMessageRelayFallback(
      fetcherUrlListFn(
        nip65: nip65,
        dmRelays: dmRelays,
        blossomServers: blossomServers,
      ),
    ),
    authPolicyOf: (event, _) => switch (wrapKeys[event.id]) {
      final key? => AuthPolicy.allow(key),
      null => null,
    },
  )..start();
  wrapKeys = WrapKeys(
    store: outgoing,
    queue: queue,
    relayManager: relayManager,
    signerFactory: _factory,
  );
  await wrapKeys.open();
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
    defaultFileServers: const [serverOne, serverTwo],
    spareFileServers: const [serverThree],
    httpClient: blossom.client,
    copyWait: copyWait,
    delays: delays,
    isPublic: (_) => true,
    wrapWork: wrapWork,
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
  final device = Device(relayManager, queue, chat);
  devices.add(device);
  return device;
}

/// Gives each test a relay and a file server, and closes what it opened.
void useChatDevices() {
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    alice = _factory.createWithNewKeyPair();
    aliceData = _factory.createWithNewKeyPair();
    bob = _factory.createWithNewKeyPair();
    bobData = _factory.createWithNewKeyPair();
    blossom = FakeBlossom([serverOne, serverTwo]);
    relay = MockRelay();
    await relay.start(
      events: [
        ...await relayListsOf(relay, alice),
        ...await relayListsOf(relay, bob),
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
}

List<String> contentsOf(Device device) => [
  for (final conversation in device.chat.conversations)
    for (final message in conversation.messages) message.content,
];

ChatMessage named(Conversation conversation, String content) =>
    conversation.messages.singleWhere((m) => m.content == content);
