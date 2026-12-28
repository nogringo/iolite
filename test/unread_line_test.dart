import 'dart:async';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

import 'local_chat.dart';

const _factory = Bip340SignerFactory();
const _phone = Size(340, 640);
const _wide = Size(1000, 800);

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  final me = _factory.createWithNewKeyPair();
  final bob = _factory.createWithNewKeyPair();
  final start = DateTime.utc(2026).millisecondsSinceEpoch ~/ 1000;

  Nip01Event fromBob(String text, int at) => Nip01Event(
    pubkey: bob.publicKey,
    kind: kChatMessageKind,
    tags: [
      ['p', me.publicKey],
    ],
    content: text,
    createdAt: start + at,
  );

  /// Runs [body] with a chat where Bob wrote [read] messages, the user
  /// answered, then Bob wrote [unread] more. A notice shows under them once
  /// Bob is found not to be [reachable].
  Future<void> withChat(
    WidgetTester tester,
    Future<void> Function(ChatService chat, Conversation conversation) body, {
    required int read,
    required int unread,
    bool reachable = true,
  }) async {
    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    final store = SqliteLocalStore.inMemory();
    final (chat, close) = (await tester.runAsync(() async {
      await relay.start();
      if (reachable) {
        relay.publish(
          await bob.sign(
            Nip01Event(
              pubkey: bob.publicKey,
              kind: 10050,
              tags: [
                ['relay', relay.url],
              ],
              content: '',
            ),
          ),
        );
      }
      final rumors = [
        for (var i = 0; i < read; i++) fromBob('read $i', i),
        if (read > 0)
          Nip01Event(
            pubkey: me.publicKey,
            kind: kChatMessageKind,
            tags: [
              ['p', bob.publicKey],
            ],
            content: 'answer',
            createdAt: start + read,
          ),
        for (var i = 0; i < unread; i++) fromBob('unread $i', read + 1 + i),
      ];
      await store.write(Tables.messages, {
        for (final rumor in rumors) rumor.id: rumor.toJsonString(),
      });
      final opened = await openChat(relay, identity: me, store: store);
      await opened.$1.openQuietly();
      return opened;
    }))!;
    final conversation = chat.conversations.single;
    expect(chat.unreadOf(conversation), unread);

    await body(chat, conversation);
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    for (var i = 0; i < 100 && !closed; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(seconds: 1));
    }
    expect(closed, isTrue);
    await tester.runAsync(relay.stop);
  }

  Future<void> open(
    WidgetTester tester,
    ChatService chat,
    Conversation conversation, {
    Size size = _phone,
    MessageTarget? target,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: textScale,
          child: child!,
        ),
        home: Scaffold(
          body: ChatView(
            key: UniqueKey(),
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: conversation,
            target: target,
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  var receivedAt = 100000;
  Future<void> receive(WidgetTester tester, ChatService chat, String text) =>
      tester.runAsync(() async {
        final giftWrap = GiftWrap(
          signer: () => bob,
          eventVerifier: Bip340EventVerifier(),
          signerFactory: _factory,
        );
        await chat.receive(
          await giftWrap.toGiftWrap(
            rumor: fromBob(text, receivedAt++),
            recipientPubkey: me.publicKey,
          ),
        );
        // the chat tells its listeners 50 ms later
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });

  final line = find.text('New messages');
  final wayBack = find.byTooltip('Latest messages');
  Finder shown(String text) => find.text(text).hitTestable();

  for (final (name, size) in [('a phone', _phone), ('a wide window', _wide)]) {
    testWidgets('on $name, a conversation opens at the first unread message '
        'when they do not fit', (tester) async {
      await withChat(tester, read: 30, unread: 40, (chat, conversation) async {
        final semantics = tester.ensureSemantics();
        await open(tester, chat, conversation, size: size);
        expect(chat.unreadOf(conversation), 0);
        expect(line.hitTestable(), findsOneWidget);
        expect(shown('unread 0'), findsOneWidget);
        expect(shown('unread 3'), findsOneWidget);
        expect(shown('answer'), findsNothing);
        expect(shown('unread 39'), findsNothing);
        expect(
          tester.getTopLeft(line).dy,
          lessThan(tester.getTopLeft(shown('unread 0')).dy),
        );
        expect(
          tester.getTopLeft(line).dy -
              tester.getTopLeft(find.byType(CustomScrollView)).dy,
          inInclusiveRange(0, 40),
        );
        expect(tester.getSemantics(line), isSemantics(isHeader: true));
        semantics.dispose();

        // what was read is above
        await tester.drag(find.byType(CustomScrollView), const Offset(0, 150));
        await tester.pump();
        expect(shown('answer'), findsOneWidget);

        await tester.tap(wayBack);
        await tester.pumpAndSettle();
        expect(shown('unread 39'), findsOneWidget);
        expect(wayBack, findsNothing);

        // the next opening has nothing unread
        await open(tester, chat, conversation, size: size);
        expect(line, findsNothing);
        expect(shown('unread 39'), findsOneWidget);
        expect(wayBack, findsNothing);
      });
    });
  }

  testWidgets('the line stays at the top when a notice comes under the '
      'messages', (tester) async {
    await withChat(tester, read: 30, unread: 40, reachable: false, (
      chat,
      conversation,
    ) async {
      await open(tester, chat, conversation);
      expect(find.textContaining('has not said where'), findsOneWidget);
      expect(line.hitTestable(), findsOneWidget);
      expect(shown('unread 0'), findsOneWidget);
      expect(shown('answer'), findsNothing);
    });
  });

  testWidgets('who read down to the last message sees those that come', (
    tester,
  ) async {
    await withChat(tester, read: 30, unread: 40, (chat, conversation) async {
      await open(tester, chat, conversation);
      expect(wayBack, findsOneWidget);
      await receive(tester, chat, 'while reading');
      await tester.pumpAndSettle();
      expect(shown('unread 0'), findsOneWidget);
      expect(shown('while reading'), findsNothing);

      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, -6000),
        9000,
      );
      await tester.pumpAndSettle();
      expect(shown('while reading'), findsOneWidget);
      expect(wayBack, findsNothing);

      await receive(tester, chat, 'at the end');
      await tester.pumpAndSettle();
      expect(shown('at the end'), findsOneWidget);

      await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(wayBack, findsOneWidget);
    });
  });

  testWidgets('a conversation whose unread messages fit opens at the latest, '
      'under a line', (tester) async {
    await withChat(tester, read: 30, unread: 3, (chat, conversation) async {
      await open(tester, chat, conversation);
      expect(line.hitTestable(), findsOneWidget);
      expect(shown('answer'), findsOneWidget);
      expect(shown('unread 0'), findsOneWidget);
      expect(shown('unread 2'), findsOneWidget);
      expect(wayBack, findsNothing);

      await receive(tester, chat, 'one more');
      await tester.pumpAndSettle();
      expect(line, findsOneWidget);
      expect(shown('one more'), findsOneWidget);
    });
  });

  testWidgets('no line is drawn where all was read', (tester) async {
    await withChat(tester, read: 30, unread: 0, (chat, conversation) async {
      await open(tester, chat, conversation);
      expect(shown('answer'), findsOneWidget);
      await receive(tester, chat, 'just came');
      await tester.pumpAndSettle();
      expect(shown('just came'), findsOneWidget);
      expect(line, findsNothing);
    });
  });

  testWidgets('the first unread message is read back from the store', (
    tester,
  ) async {
    await withChat(tester, read: 30, unread: 600, (chat, conversation) async {
      expect(conversation.messages, hasLength(500));
      await open(tester, chat, conversation);
      expect(line.hitTestable(), findsOneWidget);
      expect(shown('unread 0'), findsOneWidget);
    });
  });

  testWidgets('a search result comes before the unread messages', (
    tester,
  ) async {
    await withChat(tester, read: 30, unread: 40, (chat, conversation) async {
      final found = conversation.messages.firstWhere(
        (message) => message.content == 'read 15',
      );
      await open(tester, chat, conversation, target: MessageTarget(found.id));
      expect(shown('read 15'), findsOneWidget);
      expect(shown('unread 0'), findsNothing);
    });
  });

  testWidgets('the line fits a narrow screen with large text', (tester) async {
    await withChat(tester, read: 2, unread: 40, (chat, conversation) async {
      await open(tester, chat, conversation, textScale: 2);
      expect(line.hitTestable(), findsOneWidget);
    });
  });
}
