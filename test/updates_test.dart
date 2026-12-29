import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';
import 'package:iolite/src/updates.dart';

/// What GitHub says of a release, for the part iolite reads.
http.Response release(String version) => http.Response(
  jsonEncode({
    'tag_name': 'v$version',
    'html_url': 'https://releases.test/tag/v$version',
    'assets': [
      for (final package in ['android-arm64.apk', 'android.apk', 'macos.dmg'])
        {
          'name': 'iolite-$version-$package',
          'browser_download_url':
              'https://releases.test/iolite-$version-$package',
        },
    ],
  }),
  200,
);

void main() {
  final source = Uri.parse('https://releases.test/latest');

  late SqliteLocalStore store;
  late DateTime now;
  late Future<http.Response> Function() answer;
  late int requests;

  setUp(() {
    store = SqliteLocalStore.inMemory();
    addTearDown(store.close);
    now = DateTime(2026, 12, 29, 12);
    requests = 0;
  });

  Future<Updates> launch({String running = '0.2.0', String? package}) =>
      Updates.load(
        store: store,
        client: MockClient((request) {
          expect(request.url, source);
          requests++;
          return answer();
        }),
        source: source,
        running: running,
        package: package,
        timeout: const Duration(milliseconds: 50),
        now: () => now,
      );

  test('a newer version is looked for once a day, and still offered at the '
      'next launch until it runs', () async {
    answer = () async => release('0.2.0');
    final updates = await launch();
    var changes = 0;
    updates.addListener(() => changes++);
    await Future.wait([updates.keepUp(), updates.keepUp()]);
    expect(updates.offered, isNull);
    expect((requests, changes), (1, 1));

    answer = () async => release('0.3.0');
    now = now.add(const Duration(hours: 23));
    await updates.keepUp();
    expect(requests, 1);
    now = now.add(const Duration(hours: 1));
    await updates.keepUp();
    expect(requests, 2);
    expect(updates.offered?.version, '0.3.0');

    final next = await launch();
    await next.keepUp();
    expect(requests, 2);
    expect(next.offered?.version, '0.3.0');
    expect((await launch(running: '0.3.0')).offered, isNull);
  });

  test('versions compare as numbers', () async {
    Future<bool> offers(String version, {required String to}) async {
      answer = () async => release(version);
      now = now.add(const Duration(days: 1));
      final updates = await launch(running: to);
      await updates.keepUp();
      return updates.offered != null;
    }

    expect(await offers('0.10.0', to: '0.9.0'), isTrue);
    expect(await offers('0.2.1', to: '0.2.0'), isTrue);
    expect(await offers('1.0', to: '0.9.9'), isTrue);
    expect(await offers('0.2.0', to: '0.3.0'), isFalse);
    expect(await offers('0.2', to: '0.2.0'), isFalse);
    expect(await offers('nightly', to: '0.2.0'), isFalse);
  });

  test('the package for the device is offered, or else the page', () async {
    Future<String> downloadOf(String? package) async {
      answer = () async => release('0.3.0');
      now = now.add(const Duration(days: 1));
      final updates = await launch(package: package);
      await updates.keepUp();
      return '${updates.offered!.download}';
    }

    const root = 'https://releases.test';
    expect(await downloadOf('-android.apk'), '$root/iolite-0.3.0-android.apk');
    expect(
      await downloadOf('-android-arm64.apk'),
      '$root/iolite-0.3.0-android-arm64.apk',
    );
    expect(await downloadOf('-linux-x64.deb'), '$root/tag/v0.3.0');
    expect(await downloadOf(null), '$root/tag/v0.3.0');
    // kept for the next launch too
    expect('${(await launch()).offered!.download}', '$root/tag/v0.3.0');
  });

  test('the site is told apart by the number of its deployment', () async {
    answer = () async =>
        http.Response('{"version":"0.2.0","build_number":"44"}', 200);
    final updates = await launch(running: '43');
    await updates.keepUp();
    expect(updates.offered, isNotNull);
    expect(updates.offered!.download, isNull);
    expect((await launch(running: '44')).offered, isNull);
  });

  test('a dismissed version is not offered again, the next one is', () async {
    answer = () async => release('0.3.0');
    final updates = await launch();
    await updates.keepUp();
    await updates.dismiss();
    expect(updates.offered, isNull);

    final next = await launch();
    expect(next.offered, isNull);
    answer = () async => release('0.3.1');
    now = now.add(const Duration(days: 1));
    await next.keepUp();
    expect(next.offered?.version, '0.3.1');
  });

  test('nothing is asked nor offered once turned off', () async {
    answer = () async => release('0.3.0');
    final updates = await launch();
    await updates.keepUp();
    await updates.setOn(false);
    expect(updates.offered, isNull);

    now = now.add(const Duration(days: 2));
    final next = await launch();
    expect(next.isOn, isFalse);
    await next.keepUp();
    expect(requests, 1);

    await next.setOn(true);
    expect(requests, 2);
    expect(next.offered?.version, '0.3.0');
    expect((await launch()).isOn, isTrue);
  });

  test(
    'a check that fails keeps the last answer, and is tried again',
    () async {
      answer = () async => release('0.3.0');
      final updates = await launch();
      await updates.keepUp();
      now = now.add(const Duration(days: 2));
      for (final failure in <Future<http.Response> Function()>[
        () async => http.Response('{"message":"API rate limit exceeded"}', 403),
        () async => http.Response('<html>Sign in to this network</html>', 200),
        () async => http.Response('{"message":"something else"}', 200),
        () async => throw http.ClientException('no network'),
        () => Completer<http.Response>().future,
      ]) {
        answer = failure;
        final before = requests;
        await updates.keepUp();
        expect(requests, before + 1);
        expect(updates.offered?.version, '0.3.0');
      }
    },
  );

  test('a clock set back does not keep the answer forever', () async {
    answer = () async => release('0.2.0');
    await (await launch()).keepUp();
    now = now.subtract(const Duration(days: 300));
    await (await launch()).keepUp();
    expect(requests, 2);
  });

  test('a store that installed iolite updates it', () async {
    final messenger =
        TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    const channel = MethodChannel('iolite/updates');
    String? installer;
    messenger.setMockMethodCallHandler(channel, (_) async => installer);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(await Updates.open(store), isNotNull);
    installer = 'com.google.android.packageinstaller';
    expect(await Updates.open(store), isNotNull);
    installer = 'dev.zapstore.app';
    expect(await Updates.open(store), isNull);

    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(await Updates.open(store), isNull);
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect((await Updates.open(store))!.running, matches(r'^\d+\.\d+\.\d+$'));
  });
}
