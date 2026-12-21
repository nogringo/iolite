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

const _factory = Bip340SignerFactory();

void main() {
  late MockRelay relay;
  late LocalStore store;
  late RelayManager relayManager;
  late PublishQueue queue;
  late WrapKeys wrapKeys;
  final account = _factory.createWithNewKeyPair().publicKey;

  Future<void> launch() async {
    relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    queue = PublishQueue.withDostr(
      relayManager,
      store: LocalPublishQueueStore(store),
      authPolicyOf: (event, _) => switch (wrapKeys[event.id]) {
        final key? => AuthPolicy.allow(key),
        null => null,
      },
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
    await launch();
  });

  tearDown(() async {
    await quit();
    await relay.stop();
    await store.close();
  });

  Future<Nip01Event> publish({bool disappears = false}) async {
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
      relaySet: UrlSet.explicit([relay.url]),
      account: account,
    );
    return wrap;
  }

  Future<void> becomes(Nip01Event wrap, QueuedPublishStatus status) => queue
      .watch(wrap.id, account: account)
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

  test('the keys of an account go with it', () async {
    await publish();
    expect(await kept(), hasLength(1));
    await queue.clearLocalAccountData(account: account);
    expect(await kept(), isEmpty);
  });
}
