import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/allowlist.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

void main() {
  final alice = 'a' * 64;
  final bob = 'b' * 64;
  final source = Uri.parse('https://list.test/pubkeys.txt');

  late SqliteLocalStore store;
  late DateTime now;
  late Future<http.Response> Function() answer;
  late int downloads;

  setUp(() {
    store = SqliteLocalStore.inMemory();
    addTearDown(store.close);
    now = DateTime(2026, 12, 24, 12);
    downloads = 0;
  });

  Allowlist launch() => Allowlist(
    store: store,
    client: MockClient((request) {
      expect(request.url, source);
      downloads++;
      return answer();
    }),
    source: source,
    timeout: const Duration(milliseconds: 50),
    now: () => now,
  );

  test('the list is downloaded once a day, and there at the next launch '
      'without the network', () async {
    answer = () async => http.Response('$alice\n$bob\n', 200);
    final list = launch();
    var changes = 0;
    list.addListener(() => changes++);
    expect(list.has(alice), isFalse);
    await Future.wait([list.keepUp(), list.keepUp()]);
    expect(list.has(alice), isTrue);
    expect(list.has('c' * 64), isFalse);
    expect(changes, 1);
    now = now.add(const Duration(hours: 23));
    await list.keepUp();
    expect(downloads, 1);

    final next = launch();
    await next.keepUp();
    expect(next.has(bob), isTrue);
    expect(downloads, 1);

    // who was taken off is gone the day after
    answer = () async => http.Response('$alice\n', 200);
    now = now.add(const Duration(hours: 1));
    await next.keepUp();
    expect(downloads, 2);
    expect(next.has(alice), isTrue);
    expect(next.has(bob), isFalse);
  });

  test(
    'a download that fails leaves the last copy, and is tried again',
    () async {
      answer = () async => http.Response('$alice\n', 200);
      final list = launch();
      await list.keepUp();
      now = now.add(const Duration(days: 2));
      for (final failure in <Future<http.Response> Function()>[
        () async => http.Response('$bob\n', 503),
        () async => http.Response('<html>Sign in to this network</html>', 200),
        () async => throw http.ClientException('no network'),
        () => Completer<http.Response>().future,
      ]) {
        answer = failure;
        final before = downloads;
        await list.keepUp();
        expect(downloads, before + 1);
        expect(list.has(alice), isTrue);
        expect(list.has(bob), isFalse);
      }
    },
  );

  test('a clock set back does not keep the copy forever', () async {
    answer = () async => http.Response('$alice\n', 200);
    await launch().keepUp();
    now = now.subtract(const Duration(days: 300));
    await launch().keepUp();
    expect(downloads, 2);
  });
}
