import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/wrap_keys.dart';
import 'package:iolite/src/storage/local_publish_queue_store.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

import 'trusting_relay.dart';

const _factory = Bip340SignerFactory();

void main() {
  late MockRelay relay;
  late LocalStore store;
  late RelayManager relayManager;
  late PublishQueue queue;
  late WrapKeys wrapKeys;
  final identity = _factory.createWithNewKeyPair();
  final account = identity.publicKey;
  late NostrSigner? loggedIn;

  Future<void> launch() async {
    relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    queue = PublishQueue.withDostr(
      relayManager,
      store: LocalPublishQueueStore(store),
      publishTimeout: const Duration(seconds: 2),
      initialBackoff: const Duration(milliseconds: 100),
      tickInterval: const Duration(milliseconds: 100),
      authPolicyOf: (event, account) =>
          wrapKeys.authPolicyOf(event.id, account, loggedIn),
    );
    wrapKeys = WrapKeys(
      store: store,
      queue: queue,
      relayManager: relayManager,
      signerFactory: _factory,
    );
    await wrapKeys.open();
    queue.start();
  }

  Future<void> quit() async {
    await queue.dispose();
    await relayManager.dispose();
  }

  setUp(() async {
    relay = MockRelay(requireAuthForEvents: true);
    store = SqliteLocalStore.inMemory();
    loggedIn = identity;
    await launch();
  });

  tearDown(() async {
    await quit();
    await relay.stop();
    await store.close();
  });

  Future<Nip01Event> publish({
    bool disappears = false,
    List<MockRelay> others = const [],
    Set<RelayUrl> openTo = const {},
  }) async {
    final key = _factory.createWithNewKeyPair();
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    final wrap = await key.sign(
      Nip01Event(
        pubkey: key.publicKey,
        kind: 1059,
        tags: [
          ['p', _factory.createWithNewKeyPair().publicKey],
          if (disappears)
            ['expiration', '${tomorrow.millisecondsSinceEpoch ~/ 1000}'],
        ],
        content: '',
      ),
    );
    await wrapKeys.publish(
      (event: wrap, key: key),
      relaySet: UrlSet.explicit([
        relay.url,
        for (final other in others) other.url,
      ]),
      account: account,
      openTo: openTo,
    );
    return wrap;
  }

  Future<void> becomes(
    Nip01Event wrap,
    QueuedPublishStatus status, {
    bool openly = false,
  }) => queue
      .watch(
        wrap.id,
        account: openly ? WrapKeys.openAccountOf(account) : account,
      )
      .firstWhere((record) => record?.status == status);

  Future<Iterable<String>> kept() async {
    // the keys are told after whoever watches the queue
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return (await store.readAll(Tables.wrapKeys)).keys;
  }

  test('a wrap still authenticates after a restart, then its key and its '
      'connection go', () async {
    final wrap = await publish();
    expect(await kept(), [wrap.id]);
    await quit();

    await relay.start();
    await launch();
    await queue.publish(
      wrap,
      relaySet: UrlSet.explicit([relay.url]),
      account: account,
    );
    await becomes(wrap, QueuedPublishStatus.delivered);
    expect(relay.events.single.id, wrap.id);
    expect((relay.received('AUTH').single[1] as Map)['pubkey'], wrap.pubkey);
    expect(await kept(), isEmpty);
    expect(wrapKeys[wrap.id], isNull);
    expect(relay.connectionsAuthenticatedAs(wrap.pubkey), 0);
  });

  test('the key of a wrap that failed stays as long as the queue has the wrap, '
      'unless the message disappears', () async {
    relay.rejectEventsWith = 'blocked: not today';
    await relay.start();
    final stays = await publish();
    final disappears = await publish(disappears: true);
    await becomes(stays, QueuedPublishStatus.failed);
    await becomes(disappears, QueuedPublishStatus.failed);
    expect(await kept(), [stays.id]);

    await queue.remove(stays.id, account: account);
    expect(await kept(), isEmpty);
  });

  test('only the relay that may know who writes learns it', () async {
    final other = MockRelay(requireAuthForEvents: true);
    final unnamed = MockRelay();
    addTearDown(other.stop);
    addTearDown(unnamed.stop);
    takeWrapsFrom(relay, {account});
    await relay.start();
    await other.start();
    await unnamed.start();

    final wrap = await publish(
      others: [other],
      openTo: {relay.url, unnamed.url},
    );
    await becomes(wrap, QueuedPublishStatus.delivered, openly: true);
    expect(relay.events.single.id, wrap.id);
    expect(authenticatedOn(relay), contains(account));

    while (other.events.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(authenticatedOn(other), {wrap.pubkey});
    expect(unnamed.clients, isEmpty);
  });

  test('a relay may still know who writes after a restart, once the identity '
      'is there', () async {
    takeWrapsFrom(relay, {account});
    final wrap = await publish(openTo: {relay.url});
    await queue
        .watch(wrap.id, account: WrapKeys.openAccountOf(account))
        .firstWhere((record) => record != null);
    await quit();

    loggedIn = null;
    await relay.start();
    await launch();
    await becomes(wrap, QueuedPublishStatus.failed);
    expect(relay.events, isEmpty);
    expect(authenticatedOn(relay), {wrap.pubkey});

    loggedIn = identity;
    await becomes(wrap, QueuedPublishStatus.delivered, openly: true);
    expect(relay.events.single.id, wrap.id);
  });

  test('a wrap taken out of the queue is there for no relay', () async {
    takeWrapsFrom(relay, {account});
    final wrap = await publish(openTo: {relay.url});
    final open = WrapKeys.openAccountOf(account);
    await queue
        .watch(wrap.id, account: open)
        .firstWhere((record) => record != null);
    await wrapKeys.remove(wrap.id, account: account);
    expect(await queue.get(wrap.id, account: account), isNull);
    expect(await queue.get(wrap.id, account: open), isNull);
    expect(await kept(), isEmpty);
  });

  test('the keys of an account go with it', () async {
    await publish();
    expect(await kept(), hasLength(1));
    await queue.clearLocalAccountData(account: account);
    expect(await kept(), isEmpty);
  });
}
