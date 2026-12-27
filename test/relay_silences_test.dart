import 'package:dostr_core/dostr_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_store.dart';
import 'package:iolite/src/chat/relay_silences.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

RelayUrl _relay(String name) => RelayUrl.parse('wss://$name.example');

void main() {
  final (a, b, c) = (_relay('a'), _relay('b'), _relay('c'));
  late ChatStore store;
  late RelaySilences silences;
  late int changes;

  /// Starts iolite, with relays that first failed some hours ago.
  Future<void> launch([Map<RelayUrl, int> hours = const {}]) async {
    changes = 0;
    if (hours.isNotEmpty) {
      final now = DateTime.now().millisecondsSinceEpoch;
      await store.putSilentRelays({
        for (final MapEntry(key: relay, value: ago) in hours.entries)
          relay: now - Duration(hours: ago).inMilliseconds,
      });
    }
    silences = RelaySilences(
      store: store,
      patience: const Duration(days: 3),
      patienceForAll: const Duration(days: 1),
      onChanged: () => changes++,
    );
    await silences.open();
  }

  setUp(() {
    final local = SqliteLocalStore.inMemory();
    addTearDown(local.close);
    store = ChatStore(local);
  });

  test('a relay that just failed is not gone', () async {
    await launch();
    await silences.noteFailure(a);
    await silences.noteFailure(a);
    expect(silences.goneAmong([a]), isEmpty);
    expect(changes, 0);
  });

  test('one that fails for three days is, once it failed again', () async {
    await launch({a: 73, b: 71});
    expect(silences.goneAmong([a, b, c]), isEmpty);
    await silences.noteFailure(a);
    await silences.noteFailure(b);
    expect(silences.goneAmong([a, b, c]), {a});
  });

  test('a day is enough when none of the list answers', () async {
    await launch({a: 25, b: 25});
    await silences.noteFailure(a);
    expect(silences.goneAmong([a, b]), isEmpty);
    await silences.noteFailure(b);
    expect(silences.goneAmong([a, b]), {a, b});
    expect(silences.goneAmong([a, b, c]), isEmpty);
  });

  test('one that failed an hour ago does not hasten the others', () async {
    await launch({a: 25, b: 1});
    await silences.noteFailure(a);
    await silences.noteFailure(b);
    expect(silences.goneAmong([a, b]), isEmpty);
  });

  test('an answer starts the count again, at the next launch too', () async {
    await launch({a: 100});
    await silences.noteFailure(a);
    expect(silences.goneAmong([a]), {a});
    await silences.noteAnswer(a);
    expect(silences.goneAmong([a]), isEmpty);
    await launch();
    await silences.noteFailure(a);
    expect(silences.goneAmong([a]), isEmpty);
  });

  test('the first failure is kept for the next launch', () async {
    await launch();
    await silences.noteFailure(a);
    final since = await store.silentRelays();
    expect(since.keys, [a]);
    await launch();
    await silences.noteFailure(a);
    expect(await store.silentRelays(), since);
  });

  test('a relay that stays gone is said once', () async {
    await launch({a: 100});
    for (var i = 0; i < 3; i++) {
      await silences.noteFailure(a);
    }
    expect(changes, 1);
    await silences.noteAnswer(a);
    await silences.noteAnswer(a);
    expect(changes, 2);
  });

  test('a relay that only some devices reach is not public', () {
    for (final url in [
      'wss://relay.example.com',
      'ws://relay.example.com:7777/path',
    ]) {
      expect(isPublicRelay(RelayUrl.parse(url)), isTrue, reason: url);
    }
    for (final url in [
      'ws://localhost:4869',
      'ws://127.0.0.1:4869',
      'ws://192.168.1.12',
      'ws://[::1]:7777',
      'ws://umbrel.local:4848',
      'ws://abcdefghijklmnop.onion',
    ]) {
      expect(isPublicRelay(RelayUrl.parse(url)), isFalse, reason: url);
    }
  });
}
