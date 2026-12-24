import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/l10n/app_localizations.dart';
import 'package:iolite/src/calls/call_signals.dart' show kCallWrapKind;
import 'package:iolite/src/push/background_run.dart';
import 'package:iolite/src/push/live_connection.dart';
import 'package:iolite/src/push/push_payload.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

import 'fake_push.dart';
import 'local_only.dart';

const _factory = Bip340SignerFactory();

void main() {
  late MockRelay relay, other;
  late LocalStore store;
  late FakeBackground background;
  late RelayManager relayManager;
  late NostrSigner me;
  late List<({String id, bool mayBeOld})> came;
  late LiveConnection connection;

  /// The process starts, with what it kept.
  LiveConnection launch() => LiveConnection(
    store: store,
    background: background,
    relayManager: relayManager,
    reqs: RelayReqs(
      relayManager: relayManager,
      eventVerifier: Bip340EventVerifier(),
    ),
    signerOf: (_) => me,
    onPush: (pubkey, payload) async {
      expect(pubkey, me.publicKey);
      came.add((
        id: (payload as PushedEvent).event.id,
        mayBeOld: payload.mayBeOld,
      ));
    },
  );

  Future<Nip01Event> wrap({
    int kind = GiftWrap.kGiftWrapEventKind,
    Duration ago = Duration.zero,
  }) {
    final sender = _factory.createWithNewKeyPair();
    return sender.sign(
      Nip01Event(
        pubkey: sender.publicKey,
        kind: kind,
        tags: [
          ['p', me.publicKey],
        ],
        content: '',
        createdAt: DateTime.now().subtract(ago).millisecondsSinceEpoch ~/ 1000,
      ),
    );
  }

  Future<void> until(bool Function() isSo) async {
    final patience = Stopwatch()..start();
    while (!isSo() && patience.elapsed < const Duration(seconds: 10)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(isSo(), isTrue);
  }

  /// Once [relays] gave all they had.
  Future<void> settle(List<MockRelay> relays) async {
    // the subscription, then what the relay holds
    await until(
      () => relays.every((relay) => relay.received('REQ').length > 1),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }

  setUp(() async {
    HttpOverrides.global = LocalOnly();
    relay = MockRelay();
    other = MockRelay();
    await relay.start();
    await other.start();
    store = SqliteLocalStore.inMemory();
    background = FakeBackground();
    relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    me = _factory.createWithNewKeyPair();
    came = [];
    connection = launch();
    await connection.open();
  });

  tearDown(() async {
    await connection.remove(me.publicKey);
    await relayManager.dispose();
    await store.close();
    await relay.stop();
    await other.stop();
  });

  test('what comes is given once, and what was there may be old', () async {
    final before = [
      await wrap(ago: const Duration(days: 1)),
      await wrap(ago: const Duration(hours: 1)),
    ];
    for (final event in before) {
      relay.publish(event);
      other.publish(event);
    }
    relay.publish(await wrap(ago: const Duration(days: 4)));
    await connection.listen(me.publicKey, {relay.url, other.url});
    await settle([relay, other]);
    expect(came.map((one) => one.id).toSet(), {
      for (final event in before) event.id,
    });
    expect(came, hasLength(2));
    expect(came.every((one) => one.mayBeOld), isTrue);

    came.clear();
    // a wrap has a date before it was sent
    final message = await wrap(ago: const Duration(hours: 40));
    final call = await wrap(kind: kCallWrapKind);
    for (final event in [message, call]) {
      relay.publish(event);
      other.publish(event);
    }
    await until(() => came.length == 2);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(came, [
      (id: message.id, mayBeOld: false),
      (id: call.id, mayBeOld: false),
    ]);
  });

  test('what came while the network was gone is new', () async {
    await connection.listen(me.publicKey, {relay.url});
    await settle([relay]);
    await relay.stop();
    final missed = [
      await wrap(ago: const Duration(hours: 30)),
      await wrap(ago: const Duration(hours: 2)),
    ];
    await relay.start(events: missed);
    connection.wake();
    await until(() => came.length == 2);
    expect(came.map((one) => one.id).toSet(), {
      for (final event in missed) event.id,
    });
    expect(came.any((one) => one.mayBeOld), isFalse);
  });

  test('the next process goes on by itself, until it is turned off', () async {
    await connection.listen(me.publicKey, {relay.url});
    expect(background.isKept, isTrue);

    final next = launch();
    // the network may be there before iolite knows what it kept
    next.wake();
    expect(background.isKept, isTrue);

    background.isKept = false;
    await next.open();
    expect(next.pubkeys, [me.publicKey]);
    expect(background.isKept, isTrue);

    await next.remove(me.publicKey);
    expect(background.isKept, isFalse);
    expect(await store.readAll(Tables.push), isEmpty);
  });

  test('other message relays take the place of those before', () async {
    await connection.listen(me.publicKey, {relay.url});
    await settle([relay]);
    await connection.listen(me.publicKey, {other.url});
    await settle([other]);
    relay.publish(await wrap());
    final event = await wrap();
    other.publish(event);
    await until(() => came.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(came.map((one) => one.id), [event.id]);
  });

  test('a relay that serves only the recipient knows who asks', () async {
    relay.requireAuthForRequests = true;
    await connection.listen(me.publicKey, {relay.url});
    await until(() => relay.connectionsAuthenticatedAs(me.publicKey) == 1);
    await settle([relay]);
    final event = await wrap();
    relay.publish(event);
    await until(() => came.isNotEmpty);
    expect(came.single.id, event.id);
  });

  test('a relay that refused is asked again', () async {
    relay.closeRequestsWith = 'error: not now';
    await connection.listen(me.publicKey, {relay.url});
    await until(() => relay.received('REQ').isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    relay.closeRequestsWith = null;
    final event = await wrap();
    relay.publish(event);
    connection.wake();
    await until(() => came.isNotEmpty);
    expect(came.single.id, event.id);
  });

  test('the processor stays awake until all of it is dealt with', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('iolite/connection');
    final asked = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          asked.add(call);
          return null;
        });
    final run = BackgroundRun(() => lookupAppLocalizations(const Locale('en')));
    await run.keep();
    expect(asked.single.arguments, {
      'title': 'Connected to your message relays',
      'channelName': 'Connection',
    });
    asked.clear();
    Future<void> work(int milliseconds) => run.whileAwake(
      () => Future<void>.delayed(Duration(milliseconds: milliseconds)),
    );
    await Future.wait([work(5), work(30)]);
    expect(asked.map((call) => call.method), ['wake', 'rest']);
  });
}
