import 'dart:convert';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/calls/call_signals.dart';
import 'package:iolite/l10n/app_localizations.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/push/message_notifications.dart';
import 'package:iolite/src/push/push_delivery.dart';
import 'package:iolite/src/push/push_payload.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

import 'local_chat.dart';
import 'local_files.dart';
import 'local_only.dart';
import 'moody_signer.dart';

const _factory = Bip340SignerFactory();

/// The notification center of Android, as the plugin talks to it.
class _Tray {
  static const _channel = MethodChannel(
    'dexterous.com/flutter/local_notifications',
  );

  /// Those on screen, by tag.
  final shown = <String, Map<Object?, Object?>>{};

  /// Every one that made a sound.
  final rang = <String>[];
  Map<String, Object?>? launch;

  _Tray() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, _answer);
  }

  Future<Object?> _answer(MethodCall call) async {
    switch (call.method) {
      case 'initialize':
        return true;
      case 'show':
        final notification = call.arguments as Map;
        final details = notification['platformSpecifics'] as Map;
        final tag = details['tag'] as String;
        shown[tag] = notification;
        if (details['silent'] == false) rang.add(tag);
      case 'cancel':
        shown.remove((call.arguments as Map)['tag']);
      case 'getActiveNotifications':
        return [
          for (final tag in shown.keys) {'id': 0, 'tag': tag},
        ];
      case 'getNotificationAppLaunchDetails':
        return {
          'notificationLaunchedApp': launch != null,
          'notificationResponse': ?launch,
        };
    }
    return null;
  }

  List<Object?> get titles => [for (final one in shown.values) one['title']];
  List<Object?> get bodies => [for (final one in shown.values) one['body']];

  Map<Object?, Object?> get details =>
      shown.values.single['platformSpecifics'] as Map;

  /// The texts of the only one.
  List<Object?> get lines => [
    for (final message
        in (details['styleInformation'] as Map)['messages'] as List)
      (message as Map)['text'],
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockRelay relay;
  late MoodySigner me;
  late NostrSigner alice, bob;
  late LocalStore store;
  late _Tray tray;
  late bool isInFront;
  late List<NotificationTarget> opened;
  late List<String> calls;
  late MessageNotifications notifications;
  late PushDelivery delivery;

  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  Nip01Event rumor(
    NostrSigner from,
    String text, {
    int ago = 0,
    int kind = kChatMessageKind,
    List<String> others = const [],
    List<List<String>> tags = const [],
  }) => Nip01Event(
    pubkey: from.publicKey,
    kind: kind,
    tags: [
      for (final pubkey in [me.publicKey, ...others]) ['p', pubkey],
      ...tags,
    ],
    content: text,
    createdAt: now - ago,
  );

  Future<Nip01Event> wrap(
    NostrSigner from,
    Nip01Event rumor, {
    int? expiresAt,
  }) =>
      GiftWrap(
        signer: () => from,
        eventVerifier: Bip340EventVerifier(),
        signerFactory: _factory,
      ).toGiftWrap(
        rumor: rumor,
        recipientPubkey: me.publicKey,
        additionalTags: [
          if (expiresAt != null) ['expiration', '$expiresAt'],
        ],
      );

  /// Runs [action] on what the device keeps, as a push finds it.
  Future<bool> withChat(
    String pubkey,
    Future<void> Function(ChatService chat) action,
  ) async {
    if (pubkey != me.publicKey) return false;
    final (chat, close) = await openChat(
      relay,
      identity: me,
      store: _Kept(store),
    );
    await chat.openQuietly();
    try {
      await action(chat);
    } finally {
      await close();
    }
    return true;
  }

  Future<void> push(Nip01Event event) =>
      delivery.receive(me.publicKey, PushedEvent(event));

  /// The process that a push starts.
  Future<void> startProcess() async {
    notifications = MessageNotifications(
      profiles: Profiles(NoProfile()),
      l10n: () => lookupAppLocalizations(const Locale('en')),
      hasSeveralIdentities: () => false,
      onOpened: opened.add,
    );
    await notifications.open();
    final relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    addTearDown(relayManager.dispose);
    delivery = PushDelivery(
      withChat: withChat,
      notifications: notifications,
      verifier: Bip340EventVerifier(),
      reqs: RelayReqs(
        relayManager: relayManager,
        eventVerifier: Bip340EventVerifier(),
      ),
      onCall: (_, wrap) async => calls.add(wrap.id),
      isShown: (_) => isInFront,
      patience: const Duration(seconds: 2),
    );
  }

  setUp(() async {
    HttpOverrides.global = LocalOnly();
    FlutterSecureStorage.setMockInitialValues({});
    relay = MockRelay();
    await relay.start();
    me = MoodySigner(_factory.createWithNewKeyPair());
    alice = _factory.createWithNewKeyPair();
    bob = _factory.createWithNewKeyPair();
    store = SqliteLocalStore.inMemory();
    tray = _Tray();
    isInFront = false;
    opened = [];
    calls = [];
    await store.write(Tables.names, {
      for (final (signer, name) in [(alice, 'Alice'), (bob, 'Bob')])
        signer.publicKey: jsonEncode({
          'name': name,
          'at': DateTime.now().millisecondsSinceEpoch,
        }),
    });
    await withChat(me.publicKey, (chat) async {
      await chat.store.putFollows({alice.publicKey, bob.publicKey});
      await chat.store.putMessageRelays(
        await me.sign(
          Nip01Event(
            pubkey: me.publicKey,
            kind: 10050,
            tags: [
              ['relay', relay.url],
            ],
            content: '',
          ),
        ),
      );
    });
    await startProcess();
  });

  tearDown(() async {
    await store.close();
    await relay.stop();
  });

  test('a message shows who wrote and what, and is in the store', () async {
    await push(await wrap(alice, rumor(alice, 'Hello')));
    expect(tray.titles, ['Alice']);
    expect(tray.lines, ['Hello']);
    expect(tray.rang, hasLength(1));
    // NotificationVisibility.private: the lock screen can hide it
    expect(tray.details['visibility'], 0);
    await withChat(me.publicKey, (chat) async {
      final conversation = chat.conversations.single;
      expect(chat.messagesOf(conversation).single.content, 'Hello');
      expect(chat.unreadOf(conversation), 1);
    });
    expect(relay.clients, isEmpty, reason: 'no relay is asked');
  });

  test('a notification calls people as the user does', () async {
    await withChat(
      me.publicKey,
      (chat) async => chat.describe(alice.publicKey, name: 'Mum'),
    );
    await push(await wrap(alice, rumor(alice, 'Hello')));
    await push(await wrap(bob, rumor(bob, 'Other')));
    expect(tray.titles, unorderedEquals(['Mum', 'Bob']));
  });

  test('a notification names who the message mentions', () async {
    final carol = _factory.createWithNewKeyPair().publicKey;
    final (withBob, withCarol) = (Npub(bob.publicKey), Npub(carol));
    await push(
      await wrap(
        alice,
        rumor(
          alice,
          'Ask nostr:${withBob.encode()} or nostr:${withCarol.encode()}',
        ),
      ),
    );
    expect(tray.lines, ['Ask Bob or ${shortNpub(carol)}']);
  });

  test('a conversation has one notification, which grows', () async {
    await push(await wrap(alice, rumor(alice, 'One', ago: 2)));
    await push(await wrap(alice, rumor(alice, 'Two', ago: 1)));
    await push(await wrap(bob, rumor(bob, 'Other')));
    expect(tray.titles, unorderedEquals(['Alice', 'Bob']));
    final withAlice = tray.shown.values.firstWhere(
      (one) => one['title'] == 'Alice',
    );
    expect(withAlice['body'], 'Two');
    expect(tray.rang, hasLength(3));
  });

  test('what sets up a call goes to the calls', () async {
    Future<Nip01Event> callWrap() async => (await wrapCallEvent(
      await alice.sign(
        callEvent(
          CallSignalKind.offer,
          sender: alice.publicKey,
          recipient: me.publicKey,
          callId: 'call',
        ),
      ),
      recipient: me.publicKey,
      signerFactory: _factory,
    )).event;
    final small = await callWrap();
    await push(small);
    expect(calls, [small.id]);

    // most are too large for a push
    final large = await callWrap();
    // as an iolite-server keeps it, for a minute
    relay.onMessage = (client, message) {
      if (message case ['REQ', final String id, {'ids': [final asked]}]) {
        if (asked == large.id) client.send(['EVENT', id, large.toJson()]);
        client.send(['EOSE', id]);
        return true;
      }
      return false;
    };
    Future<void> named(String id) => delivery.receive(
      me.publicKey,
      PushedId(id, RelayUrl.parse(relay.url), kind: kCallWrapKind),
    );
    await named(large.id);
    expect(calls, [small.id, large.id]);

    await named((await callWrap()).id);
    expect(calls, hasLength(2));
    expect(tray.shown, isEmpty, reason: 'the call is over');
  });

  test('a missed call stays until the user looks at it', () async {
    await notifications.showMissedCall(
      me.publicKey,
      peer: alice.publicKey,
      name: 'Alice',
      isVideo: true,
    );
    await notifications.showCall(me.publicKey, name: 'Bob', isVideo: false);
    await withChat(me.publicKey, notifications.clearRead);
    expect(tray.bodies, ['Missed video call', 'Voice call']);
    await notifications.clearCall(me.publicKey);
    expect(tray.titles, ['Alice']);
  });

  test('a burst rings once for each conversation', () async {
    await Future.wait([
      for (final (index, text) in ['One', 'Two', 'Three'].indexed)
        push(await wrap(alice, rumor(alice, text, ago: 3 - index))),
    ]);
    expect(tray.lines, ['One', 'Two', 'Three']);
    expect(tray.rang.length, lessThan(3));
  });

  test('the same message from two relays rings once', () async {
    final event = await wrap(alice, rumor(alice, 'Hello'));
    await push(event);
    tray.shown.clear(); // the user swiped it away
    await push(event);
    expect(tray.shown, isEmpty);
    expect(tray.rang, hasLength(1));
  });

  test('nothing rings while the messages are on screen', () async {
    isInFront = true;
    await push(await wrap(alice, rumor(alice, 'Hello')));
    expect(tray.shown, isEmpty);
    await withChat(me.publicKey, (chat) async {
      expect(chat.conversations, hasLength(1));
    });
  });

  test('a group shows its name', () async {
    final others = [bob.publicKey];
    await push(
      await wrap(
        alice,
        rumor(
          alice,
          'Hi all',
          others: others,
          tags: [
            ['subject', 'Hike'],
          ],
        ),
      ),
    );
    expect(tray.titles, ['Hike']);
    expect(
      (tray.details['styleInformation'] as Map)['groupConversation'],
      isTrue,
    );
  });

  test('a stranger is neither named nor quoted, and rings once', () async {
    final stranger = _factory.createWithNewKeyPair();
    await push(await wrap(stranger, rumor(stranger, 'Buy this')));
    expect(tray.titles, ['Message requests']);
    expect(tray.bodies, ['1 request']);
    expect('${tray.shown}', isNot(contains('Buy this')));
    expect(tray.details['onlyAlertOnce'], isTrue);
  });

  test('a blocked account shows nothing', () async {
    await withChat(me.publicKey, (chat) async {
      chat.setBlocked(alice.publicKey, true);
    });
    await push(await wrap(alice, rumor(alice, 'Hello')));
    expect(tray.shown, isEmpty);
  });

  test('a muted conversation shows nothing, until it is not muted', () async {
    await withChat(me.publicKey, (chat) async {
      chat.mute(chat.conversationWith({alice.publicKey}).id);
    });
    await push(await wrap(alice, rumor(alice, 'Hello', ago: 2)));
    await push(await wrap(bob, rumor(bob, 'Other', ago: 1)));
    expect(tray.titles, ['Bob']);
    expect(tray.rang, hasLength(1));

    await withChat(me.publicKey, (chat) async {
      chat.unmute(chat.conversationWith({alice.publicKey}).id);
    });
    await push(await wrap(alice, rumor(alice, 'Again')));
    expect(tray.titles, unorderedEquals(['Alice', 'Bob']));
  });

  test('a message taken back leaves the notification', () async {
    final first = rumor(alice, 'One', ago: 2);
    final second = rumor(alice, 'Two', ago: 1);
    await push(await wrap(alice, first));
    await push(await wrap(alice, second));
    Future<void> takeBack(Nip01Event message) async => push(
      await wrap(
        alice,
        rumor(
          alice,
          '',
          kind: kDeletionKind,
          tags: [
            ['e', message.id],
            ['k', '14'],
          ],
        ),
      ),
    );
    tray.rang.clear();
    await takeBack(second);
    expect(tray.lines, ['One']);
    await takeBack(first);
    expect(tray.shown, isEmpty);
    expect(tray.rang, isEmpty);
  });

  test('a message that disappears takes its notification with it', () async {
    await push(
      await wrap(alice, rumor(alice, 'Soon gone'), expiresAt: now + 60),
    );
    expect(tray.details['timeoutAfter'], inInclusiveRange(1, 60000));
  });

  test('what was read loses its notification', () async {
    await push(await wrap(alice, rumor(alice, 'Hello')));
    await withChat(me.publicKey, (chat) async {
      chat.markRead(chat.conversations.single);
      await notifications.clearRead(chat);
    });
    expect(tray.shown, isEmpty);
  });

  test('a signer that does not open it still tells something came', () async {
    me.refuses = true;
    final event = await wrap(alice, rumor(alice, 'Hello'));
    await push(event);
    expect(tray.titles, ['New message']);
    expect(tray.bodies, [null]);
    // opened later, by a push or by the app
    me.refuses = false;
    await push(event);
    expect(tray.titles, contains('Alice'));
  });

  test('a push without the event has it asked to its relay', () async {
    final event = await wrap(alice, rumor(alice, 'A long one'));
    relay.publish(event);
    await delivery.receive(
      me.publicKey,
      PushedId(event.id, RelayUrl.parse(relay.url)),
    );
    expect(tray.lines, ['A long one']);
  });

  test('the push server does not choose the relay', () async {
    final elsewhere = MockRelay();
    await elsewhere.start();
    addTearDown(elsewhere.stop);
    final event = await wrap(alice, rumor(alice, 'Hello'));
    elsewhere.publish(event);
    await delivery.receive(
      me.publicKey,
      PushedId(event.id, RelayUrl.parse(elsewhere.url)),
    );
    expect(elsewhere.clients, isEmpty);
    expect(tray.shown, isEmpty);
  });

  test('a sync asks the message relays for what came', () async {
    final old = await wrap(bob, rumor(bob, 'Left unread', ago: 60));
    relay.publish(old);
    await push(old);
    tray.shown.clear();
    tray.rang.clear();
    relay.publish(await wrap(alice, rumor(alice, 'Held back')));
    await delivery.receive(me.publicKey, const PushedSync());
    expect(tray.titles, ['Alice']);
  });

  test('what a relay already had rings only when it is new here', () async {
    final unread = await wrap(bob, rumor(bob, 'Left unread', ago: 60));
    await push(unread);
    await startProcess();
    tray.rang.clear();
    await delivery.receive(me.publicKey, PushedEvent(unread, mayBeOld: true));
    expect(tray.rang, isEmpty);

    final missed = await wrap(alice, rumor(alice, 'While it was off'));
    await delivery.receive(me.publicKey, PushedEvent(missed, mayBeOld: true));
    expect(tray.rang, hasLength(1));
  });

  test('what the session received first still rings', () async {
    final event = await wrap(alice, rumor(alice, 'Hello'));
    await withChat(me.publicKey, (chat) => chat.receive(event));
    await push(event);
    expect(tray.rang, hasLength(1));
  });

  test('a relay that gives nothing still tells something came', () async {
    await relay.stop();
    await delivery.receive(me.publicKey, const PushedSync());
    expect(tray.titles, ['New message']);
  });

  test('an event of someone else, or forged, is left out', () async {
    final event = await wrap(alice, rumor(alice, 'Hello'));
    await push(Nip01Event.fromJson({...event.toJson(), 'sig': '0' * 128}));
    final other = await GiftWrap(
      signer: () => alice,
      eventVerifier: Bip340EventVerifier(),
      signerFactory: _factory,
    ).toGiftWrap(rumor: rumor(alice, 'x'), recipientPubkey: bob.publicKey);
    await push(other);
    expect(tray.shown, isEmpty);
  });

  test('a tap opens the conversation, once', () async {
    await push(await wrap(alice, rumor(alice, 'Hello')));
    final payload = tray.shown.values.single['payload'] as String;
    tray.launch = {'payload': payload, 'notificationResponseType': 0};
    await notifications.openLaunching();
    // the activity still says so when the app comes back in front
    await notifications.openLaunching();
    expect(opened, [
      (
        pubkey: me.publicKey,
        conversationId: conversationIdOf([me.publicKey, alice.publicKey]),
      ),
    ]);
  });

  test('a process finds the notifications of the one before', () async {
    await push(await wrap(alice, rumor(alice, 'Hello')));
    await startProcess();
    await withChat(me.publicKey, (chat) async {
      chat.markRead(chat.conversations.single);
      await notifications.clearRead(chat);
    });
    expect(tray.shown, isEmpty);
  });

  test('an identity that leaves takes its notifications away', () async {
    await push(await wrap(alice, rumor(alice, 'Hello')));
    await notifications.clear(me.publicKey);
    expect(tray.shown, isEmpty);
  });
}

/// A store that stays open when the chat is closed.
class _Kept extends ForwardingStore {
  _Kept(super.store);

  @override
  Future<void> close() async {}
}
