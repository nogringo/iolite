import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip11/dostr_nip11.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/chat_store.dart';
import 'package:iolite/src/chat/message_relays.dart';
import 'package:iolite/src/chat/scheduler_client.dart';
import 'package:iolite/src/chat/wrap_keys.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';
import 'package:iolite/src/data_keys/data_signers.dart';
import 'package:iolite/src/event_cache.dart';
import 'package:iolite/src/message_relay_checks.dart';
import 'package:iolite/src/signers/signer_codec.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

import 'fake_blossom.dart';
import 'quick_delays.dart';

const _factory = Bip340SignerFactory();

class NoProfile implements MetadataFetcher {
  @override
  Stream<Nip01Event> watch(String pubkey) => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Gives the documents of [infos], and keeps what it was asked.
class FakeRelayInfo implements RelayInfoRepository {
  final Map<String, RelayInfo> infos;
  final asked = <String>[];

  FakeRelayInfo([this.infos = const {}]);

  @override
  Future<RelayInfo?> getRelayInfo(String url) async {
    asked.add(url);
    return infos[url];
  }
}

/// Finds nothing to say against a relay that answers.
class NoDoubts implements MessageRelayChecks {
  @override
  final RelayManager relayManager;

  NoDoubts(this.relayManager);

  @override
  Future<MessageRelayCheck> check(RelayUrl relay) async => (
    verdict: (await relayManager.connectRelay(relay)).connected
        ? MessageRelayVerdict.protects
        : MessageRelayVerdict.silent,
    detail: '',
    refusesCalls: false,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A chat with one data key, and what to close once done with it.
Future<(ChatService, Future<void> Function())> openChat(
  MockRelay relay, {
  FakeBlossom? blossom,
  NostrSigner? identity,
  NostrSigner? dataKey,
  LocalStore? store,
  Scheduler? scheduler,
  String? fileServer,
  http.Client? httpClient,
  bool retriesQuickly = false,
}) async {
  identity ??= _factory.createWithNewKeyPair();
  dataKey ??= _factory.createWithNewKeyPair();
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
  final blossomServers = BlossomServersFetcher(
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
  await signers.add(dataKey);
  late final WrapKeys wrapKeys;
  final queue = PublishQueue.withDostr(
    relayManager,
    authPolicyOf: (event, account) =>
        wrapKeys.authPolicyOf(event.id, account, identity),
    store: MemoryPublishQueueStore(),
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
  )..start();
  wrapKeys = WrapKeys(
    store: SqliteLocalStore.inMemory(),
    queue: queue,
    relayManager: relayManager,
    signerFactory: _factory,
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
    blossom: Blossom(httpClient: (blossom ?? FakeBlossom(const [])).client),
    blossomServers: blossomServers,
    proposedFileServer: fileServer,
    defaultFileServers: [
      for (final server in [...?blossom?.blobs.keys])
        if (server != fileServer) server,
    ],
    spareFileServers: const [],
    httpClient: httpClient ?? (blossom ?? FakeBlossom(const [])).client,
    store: ChatStore(store ?? SqliteLocalStore.inMemory()),
    list: DataKeyList(
      keys: [DataKey(pubkey: dataKey.publicKey, scope: kDmScope)],
    ),
    dataRelays: [relay.url],
    defaultScheduler: scheduler,
    schedulerIndexers: [relay.url],
    delays: quickDelays,
    isPublic: (_) => true,
    wrapWork: 0,
  );
  return (
    chat,
    () async {
      await chat.close();
      await queue.dispose();
      await relayManager.dispose();
    },
  );
}
