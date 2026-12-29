import 'dart:convert';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/l10n/app_localizations.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/push/apple_push.dart';
import 'package:iolite/src/push/message_notifications.dart';
import 'package:iolite/src/push/notification_shelf.dart';
import 'package:iolite/src/push/push_device.dart';
import 'package:iolite/src/push/push_registration.dart';
import 'package:iolite/src/push/push_server.dart';
import 'package:iolite/src/push/push_subscriptions.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

import 'local_chat.dart';
import 'local_only.dart';
import 'moody_signer.dart';

const _factory = Bip340SignerFactory();
const _token = 'a1b2c3';
const _topic = 'com.nogringo.iolite';
const _p256dh = 'public key';
const _auth = 'secret';

/// apple/Runner/ApplePush.swift, as the Dart side talks to it.
class _Apple {
  static const _channel = MethodChannel('iolite/apple_push');

  final instances = <String>[];
  final calls = <MethodCall>[];
  final keys = <String, Uint8List>{};
  final delivered = <String>{};
  String? book;

  _Apple() {
    _messenger.setMockMethodCallHandler(_channel, _answer);
  }

  static TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Map<Object?, Object?> _arguments(MethodCall call) =>
      call.arguments as Map<Object?, Object?>? ?? const {};

  Future<Object?> _answer(MethodCall call) async {
    calls.add(call);
    final arguments = _arguments(call);
    switch (call.method) {
      case 'mayNotify':
        return true;
      case 'register':
        final instance = arguments['instance']! as String;
        if (!instances.contains(instance)) instances.add(instance);
        // Apple answers once the app asked
        Future.delayed(const Duration(milliseconds: 10), () {
          say('endpoint', {
            'instances': instances,
            'token': _token,
            'topic': _topic,
            'sandbox': true,
            'p256dh': _p256dh,
            'auth': _auth,
          });
        });
      case 'unregister':
        instances.remove(arguments['instance']);
      case 'saveKey':
        keys[arguments['pubkey']! as String] =
            arguments['secret']! as Uint8List;
      case 'keepKeys':
        final kept = (arguments['pubkeys']! as List).cast<String>();
        keys.removeWhere((pubkey, _) => !kept.contains(pubkey));
      case 'readBook':
        return book;
      case 'writeBook':
        book = arguments['book']! as String;
      case 'shown':
        return delivered.toList();
      case 'cancel':
        delivered.remove(arguments['tag']);
    }
    return null;
  }

  /// What the native side tells Dart.
  void say(String method, Object? arguments) =>
      _messenger.handlePlatformMessage(
        _channel.name,
        _channel.codec.encodeMethodCall(MethodCall(method, arguments)),
        (_) {},
      );

  Iterable<MethodCall> called(String method) =>
      calls.where((call) => call.method == method);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockRelay relay;
  late _Apple apple;
  late ApplePush device;
  late RelayManager relayManager;
  late List<Map<String, Object?>> subscribed;
  late Map<String, NostrSigner> signers;

  /// [signer] receives its messages on the relay, which calls push servers.
  Future<void> list(NostrSigner signer) async => relay.publish(
    await signer.sign(
      Nip01Event(
        pubkey: signer.publicKey,
        kind: 10050,
        tags: [
          ['relay', relay.url],
        ],
        content: '',
      ),
    ),
  );

  /// The push server sends each new callback through Apple.
  PushServer pushServer() => PushServer(
    'https://iolite.example/push',
    client: MockClient((request) async {
      if (request.url.path.endsWith('/v1/info')) {
        return http.Response(
          jsonEncode({
            'vapid': 'vapid',
            'apns': [_topic],
          }),
          200,
        );
      }
      subscribed.add(jsonDecode(request.body) as Map<String, Object?>);
      final callback = 'https://iolite.example/push/n/${subscribed.length}';
      Future.microtask(
        () => apple.say('push', {
          'instances': apple.instances,
          'content': utf8.encode(jsonEncode({'callback': callback})),
        }),
      );
      return http.Response('', 202);
    }),
  );

  Future<PushSubscriptions> launch() async {
    final reqs = RelayReqs(
      relayManager: relayManager,
      eventVerifier: Bip340EventVerifier(),
    );
    final push = PushSubscriptions(
      store: SqliteLocalStore.inMemory(),
      device: device,
      server: pushServer(),
      relayManager: relayManager,
      reqs: reqs,
      publishes: RelayPublishes(relayManager: relayManager),
      dmRelays: DmRelaysFetcher(
        reqs: reqs,
        relays: [relay.url],
        maxAge: Duration.zero,
      ),
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'supported_nips': [1, '9a'],
          }),
          200,
        ),
      ),
      signerNow: (pubkey) => signers[pubkey],
      onPush: (_, _) {},
      patience: const Duration(seconds: 2),
    );
    await push.open();
    return push;
  }

  List<Nip01Event> kindOn(int kind) => [
    for (final event in relay.events)
      if (event.kind == kind) event,
  ];

  setUp(() async {
    HttpOverrides.global = LocalOnly();
    relay = MockRelay();
    await relay.start();
    apple = _Apple();
    device = ApplePush(mayRing: (_) => true);
    relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    subscribed = [];
    signers = {};
  });

  tearDown(() async {
    await relayManager.dispose();
    await relay.stop();
  });

  test('the push server subscribes the token Apple gives, with the keys of the '
      'device', () async {
    final me = _factory.createWithNewKeyPair();
    signers[me.publicKey] = me;
    await list(me);
    final push = await launch();

    await push.turnOn(me);

    expect(push.isOn(me.publicKey), isTrue);
    expect(subscribed, [
      {
        'apns': _token,
        'topic': _topic,
        'sandbox': true,
        'p256dh': _p256dh,
        'auth': _auth,
      },
    ]);
    final subscription = kindOn(kPushSubscriptionKind).single;
    expect(
      subscription.getFirstTag('callback'),
      'https://iolite.example/push/n/1',
    );
  });

  test('calls ring on an iPhone that holds the key, not on a Mac', () {
    final held = ApplePush(mayRing: (pubkey) => pubkey == 'held');
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(held.ringsFor('held'), isTrue);
    expect(held.ringsFor('in a bunker'), isFalse);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    expect(held.ringsFor('held'), isFalse);
  });

  test('what is kept of an Apple device reads back', () {
    const encrypted = ApnsEndpoint(
      token: _token,
      topic: _topic,
      sandbox: false,
      p256dh: _p256dh,
      auth: _auth,
    );
    const ofAnOlderIolite = ApnsEndpoint(
      token: _token,
      topic: _topic,
      sandbox: false,
    );
    expect(encrypted, isNot(ofAnOlderIolite));
    for (final endpoint in [encrypted, ofAnOlderIolite]) {
      final registration = PushRegistration(
        pubkey: 'p',
        instance: 'i',
        d: 'd',
        vapid: 'v',
        endpoint: endpoint,
      );
      final read = PushRegistration.tryDecode(registration.encode())!;
      expect(read.endpoint, endpoint);
    }
  });

  test('turning off an identity asks its relays to delete its subscription, '
      'and keeps the token', () async {
    final first = MoodySigner(_factory.createWithNewKeyPair());
    final second = MoodySigner(_factory.createWithNewKeyPair());
    for (final signer in [first, second]) {
      signers[signer.publicKey] = signer;
      await list(signer);
    }
    final push = await launch();
    await push.turnOn(first);
    await push.turnOn(second);
    expect(apple.instances, hasLength(2));
    final subscription = kindOn(kPushSubscriptionKind)
        .firstWhere((event) => event.pubkey == first.publicKey);

    await push.turnOff(first.publicKey);

    expect(apple.instances, hasLength(1), reason: 'the token stays');
    final deletion = kindOn(5).single;
    expect(deletion.pubkey, first.publicKey);
    expect(deletion.getFirstTag('e'), subscription.id);
    expect(
      deletion.getFirstTag('a'),
      '$kPushSubscriptionKind:${first.publicKey}:'
      '${subscription.getFirstTag('d')}',
    );

    await push.turnOff(second.publicKey);
    expect(
      kindOn(5).map((event) => event.pubkey),
      unorderedEquals([first.publicKey, second.publicKey]),
      reason: 'Apple keeps taking pushes for a token given back',
    );
    expect(apple.instances, isEmpty);
  });

  group('the book of the extension', () {
    late NostrSigner me, alice;
    late List<String> wanted;
    late NotificationBook book;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      me = _factory.createWithNewKeyPair();
      alice = _factory.createWithNewKeyPair();
      wanted = [me.publicKey];
      book = NotificationBook(
        apple: device,
        l10n: () => lookupAppLocalizations(const Locale('fr')),
        profiles: Profiles(NoProfile()),
        hasSeveralIdentities: () => false,
        wanted: () => wanted,
        privateKeyOf: (pubkey) =>
            pubkey == me.publicKey ? hexOf(List.filled(32, 7)) : null,
      );
    });

    Map<String, Object?> written() =>
        jsonDecode(apple.book!) as Map<String, Object?>;

    test('says what iolite would show, in the language of the app', () async {
      final (chat, close) = await openChat(relay, identity: me);
      addTearDown(close);
      await list(me);
      await chat.store.putMessageRelays(relay.events.last);
      await chat.openQuietly();
      final wrap =
          await GiftWrap(
            signer: () => alice,
            eventVerifier: Bip340EventVerifier(),
            signerFactory: _factory,
          ).toGiftWrap(
            rumor: Nip01Event(
              pubkey: alice.publicKey,
              kind: kChatMessageKind,
              tags: [
                ['p', me.publicKey],
              ],
              content: 'Hello',
            ),
            recipientPubkey: me.publicKey,
          );
      await chat.receive(wrap);
      final conversation = chat.conversations.single;

      book.follow(chat);
      await book.write();
      var identity = (written()['identities'] as Map)[me.publicKey] as Map;
      expect(identity['accepted'], isEmpty, reason: 'a request');
      expect(identity['known'], isEmpty);

      chat
        ..accept(conversation)
        ..mute(conversation.id)
        ..describe(alice.publicKey, name: 'Mum', note: 'Call on Sunday');
      await book.write();
      identity = (written()['identities'] as Map)[me.publicKey] as Map;
      expect(identity['accepted'], [conversation.id]);
      expect(identity['known'], [alice.publicKey]);
      expect(identity['names'], {alice.publicKey: 'Mum'});
      expect(apple.book, isNot(contains('Sunday')));
      expect(identity['muted'], {conversation.id: 0});
      expect(identity['name'], isNull, reason: 'the only identity');
      expect(identity['relays'], [relay.url]);
      expect((written()['strings'] as Map)['voiceCall'], 'Appel vocal');
      expect(
        (written()['strings'] as Map)['groupNamed'],
        'Groupe nommé "{name}"',
      );
      expect(
        written()['strings'],
        allOf(
          containsPair('cashuToken', 'Token Cashu'),
          containsPair('lightningInvoice', 'Facture Lightning'),
          containsPair('publicNote', 'Note publique'),
          containsPair('article', 'Article'),
          containsPair('post', 'Publication'),
        ),
      );
      expect(apple.keys[me.publicKey], List.filled(32, 7));
    });

    test('forgets the identities that no longer want notifications', () async {
      await book.write();
      expect(apple.keys.keys, [me.publicKey]);

      wanted = [];
      await book.write();
      expect(apple.keys, isEmpty);
      expect(written()['identities'], isEmpty);
    });
  });

  test('what the extension showed is taken away once read', () async {
    final notifications = MessageNotifications(
      profiles: Profiles(NoProfile()),
      l10n: () => lookupAppLocalizations(const Locale('en')),
      hasSeveralIdentities: () => false,
      onOpened: (_) {},
      shelf: device,
    );
    await notifications.open();
    const tag = 'me:conversation';
    apple.delivered.add(tag);

    await notifications.recall();
    await notifications.clear('me');

    expect(apple.delivered, isEmpty);
    expect(
      apple.called('cancel').map((call) => (call.arguments as Map)['tag']),
      [tag],
    );
  });

  test('a tap on what the extension showed opens its conversation', () async {
    final opened = <NotificationTarget>[];
    final notifications = MessageNotifications(
      profiles: Profiles(NoProfile()),
      l10n: () => lookupAppLocalizations(const Locale('en')),
      hasSeveralIdentities: () => false,
      onOpened: opened.add,
      shelf: device,
    );
    await notifications.open();

    apple.say(
      'tap',
      jsonEncode({'pubkey': 'me', 'conversation': 'c', 'at': 1}),
    );
    await pumpEventQueue();

    expect(opened, [(pubkey: 'me', conversationId: 'c')]);
  });

  test('a notification of iolite says which identity it is for', () async {
    await device.post(
      NotificationContent(
        tag: 'me:c',
        title: 'Alice',
        payload: '{}',
        alerts: true,
        identity: 'Work',
        group: 'Hike',
        messages: [
          (sender: 'Alice', senderKey: 'a', text: 'Hi', at: DateTime(2026)),
        ],
      ),
    );
    expect(apple.called('post').single.arguments, {
      'tag': 'me:c',
      'title': 'Alice',
      'subtitle': 'Work',
      'body': 'Alice: Hi',
      'payload': '{}',
      'alerts': true,
    });
  });
}
