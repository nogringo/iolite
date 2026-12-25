import 'dart:convert';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/push/live_connection.dart';
import 'package:iolite/src/push/push_device.dart';
import 'package:iolite/src/push/push_payload.dart';
import 'package:iolite/src/push/push_registration.dart';
import 'package:iolite/src/push/push_subscriptions.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

import 'fake_push.dart';
import 'local_only.dart';
import 'moody_signer.dart';

void main() {
  late MockRelay relay, other;
  late FakeDevice device;
  late FakePushServer server;
  late LocalStore store;
  late RelayManager relayManager;
  late MoodySigner signer;
  late Set<String> calling;
  late List<(String, PushPayload)> pushed;
  late PushSubscriptions push;
  late FakeBackground background;

  /// Whether iolite may run once closed.
  late bool mayConnect;

  /// Runs when a relay is asked what it can do.
  void Function()? onAskedRelay;

  var listedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 100;

  /// The identity receives its messages on [relays].
  Future<void> list(List<MockRelay> relays) async {
    final event = await signer.sign(
      Nip01Event(
        pubkey: signer.publicKey,
        kind: 10050,
        tags: [
          for (final relay in relays) ['relay', relay.url],
        ],
        content: '',
        createdAt: listedAt++,
      ),
    );
    relay.publish(event);
  }

  /// The app starts, with what it kept.
  Future<PushSubscriptions> launch() async {
    final reqs = RelayReqs(
      relayManager: relayManager,
      eventVerifier: Bip340EventVerifier(),
    );
    final launched = PushSubscriptions(
      store: store,
      device: device,
      server: server.server,
      relayManager: relayManager,
      reqs: reqs,
      publishes: RelayPublishes(relayManager: relayManager),
      dmRelays: DmRelaysFetcher(
        reqs: reqs,
        relays: [relay.url],
        maxAge: Duration.zero,
      ),
      client: MockClient((request) async {
        onAskedRelay?.call();
        return http.Response(
          jsonEncode({
            'supported_nips': [
              1,
              if (calling.contains('${request.url.port}')) '9a',
            ],
          }),
          200,
        );
      }),
      signerNow: (pubkey) => pubkey == signer.publicKey ? signer : null,
      onPush: (pubkey, payload) => pushed.add((pubkey, payload)),
      patience: const Duration(milliseconds: 300),
      connection: !mayConnect
          ? null
          : LiveConnection(
              store: store,
              background: background,
              relayManager: relayManager,
              reqs: reqs,
              signerOf: (_) => signer,
              onPush: (pubkey, payload) async => pushed.add((pubkey, payload)),
            ),
    );
    await launched.open();
    return launched;
  }

  String portOf(MockRelay relay) => '${Uri.parse(relay.url).port}';

  List<Nip01Event> subscriptionsOn(MockRelay relay) => [
    for (final event in relay.events)
      if (event.kind == kPushSubscriptionKind) event,
  ];

  /// Moves the last check of what is kept [time] back.
  Future<void> age(Duration time, {int? expiration}) async {
    final key = signer.publicKey;
    final saved = jsonDecode((await store.read(Tables.push, key))!) as Map;
    saved['checkedAt'] = (saved['checkedAt'] as int) - time.inSeconds;
    if (expiration != null) {
      for (final tag in saved['subscription']['tags'] as List) {
        if (tag[0] == 'expiration') tag[1] = '$expiration';
      }
    }
    await store.write(Tables.push, {key: jsonEncode(saved)});
  }

  Matcher fails(PushProblem problem) => throwsA(
    isA<PushException>().having((e) => e.problem, 'problem', problem),
  );

  setUp(() async {
    HttpOverrides.global = LocalOnly();
    relay = MockRelay();
    other = MockRelay();
    await relay.start();
    await other.start();
    device = FakeDevice();
    server = FakePushServer(device);
    store = SqliteLocalStore.inMemory();
    relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    signer = MoodySigner(const Bip340SignerFactory().createWithNewKeyPair());
    calling = {portOf(relay)};
    background = FakeBackground();
    mayConnect = false;
    onAskedRelay = null;
    pushed = [];
    await list([relay, other]);
    signer.signed.clear();
    push = await launch();
  });

  tearDown(() async {
    await relayManager.dispose();
    await store.close();
    await relay.stop();
    await other.stop();
  });

  test('one signature asks the relays that can to wake the device', () async {
    await push.turnOn(signer);

    expect(push.isOn(signer.publicKey), isTrue);
    expect(signer.signed.where((event) => event.kind == 30390), hasLength(1));
    final subscription = subscriptionsOn(relay).single;
    expect(subscription.pubkey, signer.publicKey);
    expect(subscription.getTags('relay'), [relay.url]);
    expect(subscription.getFirstTag('callback'), server.callbacks.single);
    expect(jsonDecode(subscription.getFirstTag('filter')!), {
      'kinds': [1059],
      '#p': [signer.publicKey],
    });
    final lifetime =
        int.parse(subscription.getFirstTag('expiration')!) -
        subscription.createdAt;
    expect(Duration(seconds: lifetime), const Duration(days: 90));
    // the callback is a secret, for the relays that use it
    expect(subscriptionsOn(other), isEmpty);
    expect(device.instances.keys.single, isNot(contains(signer.publicKey)));
  });

  test('a device that rings for calls asks for them, also later', () async {
    List<Object?> kinds() =>
        (jsonDecode(subscriptionsOn(relay).last.getFirstTag('filter')!)
                as Map)['kinds']
            as List;
    await push.turnOn(signer);
    expect(kinds(), [1059]);

    // a new version of iolite
    device.ringsForCalls = true;
    signer.signed.clear();
    await push.keepUp(signer);
    expect(kinds(), [1059, 21059]);
    await push.keepUp(signer, now: true);
    expect(signer.signed.where((event) => event.kind == 30390), hasLength(1));
  });

  test('an Apple device takes its callback from the answer', () async {
    device.isApple = true;
    server.isMute = true;
    await push.turnOn(signer);

    expect(push.isOn(signer.publicKey), isTrue);
    expect(
      subscriptionsOn(relay).single.getFirstTag('callback'),
      server.callbacks.single,
    );
  });

  group('an Apple device subscribed before it had keys', () {
    const keys = (p256dh: 'p', auth: 'a');

    setUp(() async {
      device.isApple = true;
      await push.turnOn(signer);
      expect(server.asked.single.keys, isNot(contains('p256dh')));
      signer.signed.clear();
      // a new version of iolite
      device.appleKeys = keys;
    });

    Future<void> expectEncrypted(PushSubscriptions push) async {
      await _until(() => server.asked.length == 2);
      await _until(() => push.isOn(signer.publicKey));
      expect(server.asked.last, containsPair('p256dh', keys.p256dh));
      expect(server.asked.last, containsPair('auth', keys.auth));
      expect(
        subscriptionsOn(relay).single.getFirstTag('callback'),
        server.callbacks.last,
      );
      expect(signer.signed.where((event) => event.kind == 30390), hasLength(1));
      await push.keepUp(signer, now: true);
      expect(server.asked, hasLength(2));
      expect(signer.signed.where((event) => event.kind == 30390), hasLength(1));
    }

    test('subscribes again with them, for one signature', () async {
      final next = await launch();
      await next.keepUp(signer);
      await expectEncrypted(next);
    });

    /// Gives them the first time it runs.
    void Function() giving() {
      final instance = device.instances.keys.single;
      var isGiven = false;
      return () {
        if (isGiven) return;
        isGiven = true;
        device.say(
          EndpointGiven(
            instance,
            ApnsEndpoint(
              token: instance,
              topic: 'app',
              sandbox: false,
              p256dh: keys.p256dh,
              auth: keys.auth,
            ),
          ),
        );
      };
    }

    test('also when they come while its subscription is checked', () async {
      device.isSilent = true;
      await age(const Duration(days: 2), expiration: 0);
      onAskedRelay = giving();
      final next = await launch();
      await next.keepUp(signer);
      await expectEncrypted(next);
    });

    test('also when they come while the server gives a callback', () async {
      device.isSilent = true;
      server.callbacks.clear();
      await age(const Duration(days: 2));
      final next = await launch();
      server
        ..asked.clear()
        ..onAsked = giving();
      await next.keepUp(signer);
      await expectEncrypted(next);
    });
  });

  test('one subscription names every relay that can', () async {
    calling.add(portOf(other));
    await push.turnOn(signer);
    expect(subscriptionsOn(relay).single.getTags('relay'), [
      relay.url,
      other.url,
    ]);
    expect(subscriptionsOn(other).single.id, subscriptionsOn(relay).single.id);
  });

  test('the next launch signs nothing and asks nothing new', () async {
    await push.turnOn(signer);
    signer.signed.clear();
    final next = await launch();
    expect(next.isOn(signer.publicKey), isTrue);
    await next.keepUp(signer);
    await age(const Duration(days: 2));
    final later = await launch();
    await later.keepUp(signer);
    expect(later.isOn(signer.publicKey), isTrue);
    expect(signer.signed.where((event) => event.kind == 30390), isEmpty);
    expect(server.callbacks, hasLength(1));
    // UnifiedPush asks for it at each launch
    expect(device.registrations, greaterThanOrEqualTo(3));
  });

  test('a relay that lost the subscription gets the same one back', () async {
    await push.turnOn(signer);
    final lost = subscriptionsOn(relay).single;
    relay.events.remove(lost);
    signer.signed.clear();
    await age(const Duration(days: 2));
    final next = await launch();
    await next.keepUp(signer);
    expect(subscriptionsOn(relay).single.id, lost.id);
    expect(signer.signed.where((event) => event.kind == 30390), isEmpty);
  });

  test('a callback the server forgot is replaced', () async {
    await push.turnOn(signer);
    server.callbacks.clear();
    await age(const Duration(days: 2));
    final next = await launch();
    await next.keepUp(signer);
    expect(next.isOn(signer.publicKey), isTrue);
    expect(
      subscriptionsOn(relay).single.getFirstTag('callback'),
      server.callbacks.single,
    );
  });

  test('a subscription is signed again before it expires', () async {
    await push.turnOn(signer);
    final before = subscriptionsOn(relay).single;
    final soon = DateTime.now().add(const Duration(days: 29));
    await age(
      const Duration(days: 2),
      expiration: soon.millisecondsSinceEpoch ~/ 1000,
    );
    final next = await launch();
    await next.keepUp(signer);
    final after = subscriptionsOn(relay).single;
    expect(after.id, isNot(before.id));
    expect(after.dTag, before.dTag);
    expect(after.getFirstTag('callback'), before.getFirstTag('callback'));
  });

  test('a new endpoint gets a new callback, with nothing asked', () async {
    await push.turnOn(signer);
    final instance = device.instances.keys.single;
    final before = subscriptionsOn(relay).single;
    device.say(
      EndpointGiven(instance, FakeDevice.endpointOf(instance, '~changed')),
    );
    await _until(() => subscriptionsOn(relay).single.id != before.id);
    await _until(() => push.isOn(signer.publicKey));
    expect(
      subscriptionsOn(relay).single.getFirstTag('callback'),
      server.callbacks.last,
    );
  });

  test('a push server with a new key gets another instance', () async {
    await push.turnOn(signer);
    final before = device.instances.keys.single;
    server
      ..callbacks.clear()
      ..vapid = 'another';
    await age(const Duration(days: 2));
    final next = await launch();
    await next.keepUp(signer);
    expect(device.instances.values, ['another']);
    expect(device.instances.keys, isNot(contains(before)));
    expect(next.isOn(signer.publicKey), isTrue);
  });

  test('other message relays are asked in turn', () async {
    await push.turnOn(signer);
    calling.add(portOf(other));
    await list([other]);
    await push.keepUp(signer, now: true);
    expect(subscriptionsOn(other).single.getTags('relay'), [other.url]);
    expect(push.isOn(signer.publicKey), isTrue);
  });

  test('the app coming back in front leaves one being turned on', () async {
    // Android's question about the permission hides the app for a moment
    final turningOn = push.turnOn(signer);
    await _until(() => push.isWanted(signer.publicKey));
    await push.keepUp(signer);
    await turningOn;
    expect(push.isOn(signer.publicKey), isTrue);
  });

  test('turned off, nothing is left on the device or signed', () async {
    await push.turnOn(signer);
    signer.signed.clear();
    await push.turnOff(signer.publicKey);
    expect(push.isWanted(signer.publicKey), isFalse);
    expect(device.instances, isEmpty);
    expect(await store.readAll(Tables.push), isEmpty);
    expect(signer.signed, isEmpty);
  });

  test('a distributor that left turns the notifications off', () async {
    await push.turnOn(signer);
    device.say(EndpointGone(device.instances.keys.single));
    await _until(() => !push.isWanted(signer.publicKey));

    await push.turnOn(signer);
    device.installed = null;
    await push.keepUp(signer);
    expect(push.isWanted(signer.publicKey), isFalse);
  });

  group('when it cannot work, it says why and leaves nothing', () {
    Future<void> expectFailure(PushProblem problem) async {
      await expectLater(push.turnOn(signer), fails(problem));
      expect(push.isWanted(signer.publicKey), isFalse);
      expect(device.instances, isEmpty);
      expect(await store.readAll(Tables.push), isEmpty);
    }

    test('no relay calls push servers', () async {
      calling.clear();
      await expectFailure(PushProblem.noRelay);
      expect(device.registrations, 0);
    });

    test('the user does not allow notifications', () async {
      device.isAllowed = false;
      await expectFailure(PushProblem.notAllowed);
    });

    test('a browser asks the user first, while the tap is recent', () async {
      calling.clear();
      device
        ..isBrowser = true
        ..isAllowed = false;
      await expectFailure(PushProblem.notAllowed);
    });

    test('no app receives the pushes', () async {
      device.installed = null;
      await expectFailure(PushProblem.noDistributor);
    });

    test('that app refuses or says nothing', () async {
      device.refusal = 'no network';
      await expectFailure(PushProblem.distributorFailed);
      device
        ..refusal = null
        ..isSilent = true;
      await expectFailure(PushProblem.distributorFailed);
    });

    test('the push server is down', () async {
      server.isDown = true;
      await expectFailure(PushProblem.serverFailed);
    });

    test('the signer refuses', () async {
      signer.refuses = true;
      await expectFailure(PushProblem.notSigned);
    });

    test('the relay refuses', () async {
      relay.rejectEventsWith = 'blocked: not here';
      await expectFailure(PushProblem.relaysRefused);
    });
  });

  test('a callback that comes late still turns them on', () async {
    server.isMute = true;
    await expectLater(push.turnOn(signer), fails(PushProblem.nothingCame));
    expect(push.isWanted(signer.publicKey), isTrue);
    expect(push.isOn(signer.publicKey), isFalse);
    // the user opened the distributor
    device.push(device.instances.keys.single, {
      'callback': server.callbacks.single,
    });
    await _until(() => push.isOn(signer.publicKey));
    expect(subscriptionsOn(relay), hasLength(1));
  });

  test('a push goes to the identity of its instance', () async {
    await push.turnOn(signer);
    device.push(device.instances.keys.single, {'sync': true});
    await _until(() => pushed.isNotEmpty);
    final (pubkey, payload) = pushed.single;
    expect(pubkey, signer.publicKey);
    expect(payload, isA<PushedSync>());
  });

  test('an instance nobody knows is unregistered', () async {
    device.instances['left over'] = 'vapid';
    device.push('left over', {'sync': true});
    await _until(() => device.instances.isEmpty);
    expect(pushed, isEmpty);
  });

  test('a callback that is not of the push server is not signed', () async {
    server.isMute = true;
    final turningOn = push.turnOn(signer);
    final failure = expectLater(turningOn, fails(PushProblem.nothingCame));
    await _until(() => server.callbacks.isNotEmpty);
    device.push(device.instances.keys.single, {
      'callback': 'https://elsewhere.example/n/1',
    });
    await failure;
    expect(subscriptionsOn(relay), isEmpty);
  });

  test('who said no is not asked again, until they turn it on', () async {
    await push.decline(signer.publicKey);
    final next = await launch();
    expect(next.isDeclined(signer.publicKey), isTrue);
    await next.turnOn(signer);
    expect(next.isDeclined(signer.publicKey), isFalse);
    expect((await launch()).isDeclined(signer.publicKey), isFalse);
  });

  group('without a distributor, iolite listens by itself', () {
    setUp(() async {
      device.installed = null;
      mayConnect = true;
      push = await launch();
    });

    test('with nothing signed, whatever the relays can', () async {
      calling.clear();
      await push.decline(signer.publicKey);
      await push.turnOn(signer);
      expect(push.isOn(signer.publicKey), isTrue);
      expect(push.isDeclined(signer.publicKey), isFalse);
      expect(background.isKept, isTrue);
      expect(signer.signed, isEmpty);
      expect(server.callbacks, isEmpty);

      final launched = await launch();
      expect(launched.isConnected(signer.publicKey), isTrue);
      await launched.turnOff(signer.publicKey);
      expect(launched.isWanted(signer.publicKey), isFalse);
      expect(background.isKept, isFalse);
      await push.turnOff(signer.publicKey);
    });

    test('unless the user does not allow notifications', () async {
      device.isAllowed = false;
      await expectLater(push.turnOn(signer), fails(PushProblem.notAllowed));
      expect(push.isWanted(signer.publicKey), isFalse);
      expect(background.isKept, isFalse);
    });

    test('on the message relays of the moment', () async {
      await push.turnOn(signer);
      await list([other]);
      await push.keepUp(signer, now: true);
      final saved = (await store.readAll(Tables.push)).values.single;
      expect(jsonDecode(saved), [other.url]);
      await push.forget(signer.publicKey);
      expect(await store.readAll(Tables.push), isEmpty);
    });

    test('in place of a distributor that left', () async {
      device.installed = 'ntfy';
      await push.turnOn(signer);
      expect(push.isConnected(signer.publicKey), isFalse);
      device.installed = null;
      await push.turnOn(signer);
      expect(push.isConnected(signer.publicKey), isTrue);
      expect(await store.readAll(Tables.push), hasLength(1));
      await push.turnOff(signer.publicKey);
    });

    test('until one receives the pushes', () async {
      await push.turnOn(signer);
      device.installed = 'ntfy';
      await push.turnOn(signer);
      expect(push.isConnected(signer.publicKey), isFalse);
      expect(push.isOn(signer.publicKey), isTrue);
      expect(background.isKept, isFalse);
      mayConnect = true;
      expect((await launch()).isOn(signer.publicKey), isTrue);
    });
  });

  test('what a push server sends is read', () {
    PushPayload? read(Object? json) =>
        PushPayload.tryParse(utf8.encode(jsonEncode(json)));
    expect(read({'id': 'a', 'relay': 'wss://relay.example'}), isA<PushedId>());
    expect(read({'callback': 'https://a'}), isA<PushedCallback>());
    expect(read({'sync': true}), isA<PushedSync>());
    expect(read({'event': 'no'}), isNull);
    expect(read('text'), isNull);
    expect(PushPayload.tryParse([0xff, 0x00]), isNull);
  });
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue);
}
