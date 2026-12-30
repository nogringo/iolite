import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_store.dart';
import 'package:iolite/src/chat/relay_history.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

const _kind = 1;
const _day = 24 * 60 * 60;

int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

Future<void> _until(bool Function() condition) async {
  final waited = Stopwatch()..start();
  while (!condition()) {
    if (waited.elapsed > const Duration(seconds: 15)) {
      fail('condition not met after 15 seconds');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  final author = const Bip340SignerFactory().createWithNewKeyPair();
  late MockRelay relay;
  late RelayManager relayManager;
  late SqliteLocalStore store;
  late Set<String> received;
  late int timesRead;
  final histories = <RelayHistory>[];

  Future<Nip01Event> event(int createdAt, [String content = '']) => author.sign(
    Nip01Event(
      pubkey: author.publicKey,
      kind: _kind,
      tags: const [],
      content: content,
      createdAt: createdAt,
    ),
  );

  RelayHistory open() {
    final history = RelayHistory(
      relayManager: relayManager,
      reqs: RelayReqs(
        relayManager: relayManager,
        eventVerifier: Bip340EventVerifier(),
      ),
      store: ChatStore(store),
      lane: author.publicKey,
      relays: [relay.url],
      filter: Filter(kinds: [_kind], authors: [author.publicKey]),
      auth: AuthPolicy.allow(author),
      onEvent: (event) async => received.add(event.id),
      onOutcomes: (_) {},
      onRead: () => timesRead++,
      pageSize: 10,
    )..open();
    histories.add(history);
    return history;
  }

  /// The filters of the pages asked for, without those of the live request.
  List<Map<String, dynamic>> pages() => [
    for (final message in relay.received('REQ'))
      if ((message[2] as Map<String, dynamic>)['limit'] == 10)
        message[2] as Map<String, dynamic>,
  ];

  setUp(() async {
    relay = MockRelay();
    await relay.start();
    relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    store = SqliteLocalStore.inMemory();
    received = {};
    timesRead = 0;
  });

  tearDown(() async {
    for (final history in histories) {
      await history.close();
    }
    histories.clear();
    await relayManager.dispose();
    await store.close();
    await relay.stop();
  });

  test('what a relay serves in several pages is all read', () async {
    final now = _now();
    final events = [
      for (var i = 0; i < 25; i++) await event(now - i * _day * 30),
      // cut by a page, in one second
      for (var i = 0; i < 8; i++) await event(now - 4 * _day * 30, '$i'),
    ];
    events.forEach(relay.publish);

    open();
    await _until(() => timesRead == 1);
    expect(received, events.map((event) => event.id).toSet());
    expect(pages().length, greaterThan(3));
  });

  test('the next launch reads the last month alone', () async {
    final now = _now();
    for (var i = 0; i < 25; i++) {
      relay.publish(await event(now - i * _day * 10));
    }
    await open().close();
    expect(timesRead, 0);

    final first = open();
    await _until(() => timesRead == 1);
    await first.close();
    final asked = pages().length;
    received.clear();

    open();
    await _until(() => timesRead == 2);
    final since = pages().skip(asked).map((page) => page['since']).toSet();
    expect(since, hasLength(1));
    expect(since.single, closeTo(now - 30 * _day, 60));
    expect(received, hasLength(lessThan(6)));
  });

  test('a page a relay does not give is asked again later', () async {
    final now = _now();
    for (var i = 0; i < 25; i++) {
      relay.publish(await event(now - i * _day * 30));
    }
    relay.onMessage = (client, message) {
      if (message.first != 'REQ') return false;
      if ((message[2] as Map)['until'] == null) return false;
      client.send(['CLOSED', message[1], 'error: too busy']);
      return true;
    };
    final first = open();
    await _until(() => received.length == 10);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(timesRead, 0);
    await first.close();

    // nothing says the history was read
    relay.onMessage = null;
    open();
    await _until(() => timesRead == 1);
    expect(received, hasLength(25));
  });

  test('what came while the connection was lost is read', () async {
    open();
    await _until(() => timesRead == 1);

    await relay.stop();
    final now = _now();
    for (var i = 0; i < 12; i++) {
      relay.publish(await event(now - i));
    }
    await relay.start(events: List.of(relay.events));
    await _until(() => received.length == 12);
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('an event that comes is given at once, whatever its date', () async {
    open();
    await _until(() => timesRead == 1);
    final old = await event(_now() - 400 * _day);
    relay.publish(old);
    await _until(() => received.contains(old.id));
  });

  test('a relay that did not answer at first is listened to once it '
      'does', () async {
    await relay.stop();
    open();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await relay.start();
    final late = await event(_now());
    relay.publish(late);
    await _until(() => received.contains(late.id));
  });

  test('a relay that was given up is listened to once it is back', () async {
    await relayManager.dispose();
    relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
      reconnectGiveUpAfter: const Duration(seconds: 1),
    );
    open();
    await _until(() => timesRead == 1);
    await relay.stop();
    await Future<void>.delayed(const Duration(seconds: 3));
    await relay.start();
    final late = await event(_now());
    relay.publish(late);
    await _until(() => received.contains(late.id));
  });

  test('a retry does not wait for its turn', () async {
    await relay.stop();
    final history = open();
    // the fourth attempt is 16 seconds after the third
    await Future<void>.delayed(const Duration(seconds: 15));
    await relay.start();
    final late = await event(_now());
    relay.publish(late);
    history.retryNow();
    final waited = Stopwatch()..start();
    await _until(() => received.contains(late.id));
    expect(waited.elapsed, lessThan(const Duration(seconds: 5)));
  });
}
