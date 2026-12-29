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
import 'package:iolite/src/data_keys/data_events.dart';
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
  final myData = _factory.createWithNewKeyPair();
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
      final opened = await openChat(
        relay,
        identity: me,
        dataKey: myData,
        store: store,
      );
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

  /// Has [texts] come at once, each sent after the one before.
  Future<void> receiveAll(
    WidgetTester tester,
    ChatService chat,
    List<String> texts, {
    NostrSigner? from,
    int? at,
  }) => tester.runAsync(() async {
    final sender = from ?? bob;
    final giftWrap = GiftWrap(
      signer: () => sender,
      eventVerifier: Bip340EventVerifier(),
      signerFactory: _factory,
    );
    var sentAt = at ?? receivedAt;
    if (at == null) receivedAt += texts.length;
    final wraps = [
      for (final text in texts)
        await giftWrap.toGiftWrap(
          rumor: Nip01Event(
            pubkey: sender.publicKey,
            kind: kChatMessageKind,
            tags: [
              ['p', sender == me ? bob.publicKey : me.publicKey],
            ],
            content: text,
            createdAt: start + sentAt++,
          ),
          recipientPubkey: me.publicKey,
        ),
    ];
    await Future.wait(wraps.map(chat.receive));
    // the chat tells its listeners 50 ms later
    await Future<void>.delayed(const Duration(milliseconds: 200));
  });

  Future<void> receive(WidgetTester tester, ChatService chat, String text) =>
      receiveAll(tester, chat, [text]);

  /// When a message sent once the conversation is open is.
  int soon() => DateTime.now().millisecondsSinceEpoch ~/ 1000 + 5 - start;

  /// Has another device of the user say they read what was sent up to [at].
  Future<void> readElsewhere(
    WidgetTester tester,
    ChatService chat,
    Conversation conversation, {
    required int at,
  }) => tester.runAsync(() async {
    await chat.receive(
      await sealData(
        myData,
        kind: kDataStateKind,
        tags: [
          ['d', 'marker'],
        ],
        content: {
          'name': readMarkerOf(conversation.id),
          'content': '${(start + at) * 1000}',
        },
        createdAt: start + soon(),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 200));
  });

  void leave(WidgetTester tester) => tester.binding
    ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
    ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
    ..handleAppLifecycleStateChanged(AppLifecycleState.paused);

  Future<void> comeBack(WidgetTester tester) async {
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
  }

  List<String> missed(int from, int to) => [
    for (var i = from; i < to; i++) 'missed $i',
  ];

  final line = find.text('New messages');
  final wayBack = find.byTooltip('Latest messages');
  Finder shown(String text) => find.text(text).hitTestable();

  /// The button that leads to the latest message, which says that [count] came.
  Finder wayBackWith(int count) =>
      find.descendant(of: wayBack, matching: find.text('$count'));
  final anyCount = find.descendant(
    of: wayBack,
    matching: find.textContaining(RegExp(r'\d')),
  );

  Future<void> scrollUp(WidgetTester tester, double by) async {
    await tester.drag(find.byType(CustomScrollView), Offset(0, by));
    await tester.pumpAndSettle();
  }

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
      expect(find.textContaining('You cannot write to'), findsOneWidget);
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
      await receiveAll(tester, chat, ['just came'], at: soon());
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

  group('opened before the relays gave its new messages', () {
    testWidgets('a conversation goes to the first of them', (tester) async {
      await withChat(tester, read: 30, unread: 0, (chat, conversation) async {
        await open(tester, chat, conversation);
        expect(line, findsNothing);

        await receiveAll(tester, chat, missed(10, 40), at: 400010);
        await tester.pumpAndSettle();
        expect(chat.unreadOf(conversation), 0);
        expect(line.hitTestable(), findsOneWidget);
        expect(shown('missed 10'), findsOneWidget);
        expect(shown('missed 39'), findsNothing);

        await receiveAll(tester, chat, missed(0, 10), at: 400000);
        await tester.pumpAndSettle();
        expect(line.hitTestable(), findsOneWidget);
        expect(shown('missed 0'), findsOneWidget);
        expect(shown('answer'), findsNothing);
      });
    });

    testWidgets('a conversation goes to the line it already shows when they no '
        'longer fit', (tester) async {
      await withChat(tester, read: 30, unread: 3, (chat, conversation) async {
        await open(tester, chat, conversation);
        expect(shown('answer'), findsOneWidget);
        await receiveAll(tester, chat, missed(0, 40));
        await tester.pumpAndSettle();
        expect(line.hitTestable(), findsOneWidget);
        expect(shown('unread 0'), findsOneWidget);
        expect(shown('answer'), findsNothing);
        expect(shown('missed 39'), findsNothing);
      });
    });

    testWidgets('a conversation stays at a search result', (tester) async {
      await withChat(tester, read: 30, unread: 0, (chat, conversation) async {
        final found = conversation.messages.firstWhere(
          (message) => message.content == 'read 15',
        );
        await open(tester, chat, conversation, target: MessageTarget(found.id));
        final at = tester.getTopLeft(shown('read 15'));
        await receiveAll(tester, chat, missed(0, 40));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(shown('read 15')), at);
      });
    });

    testWidgets('what was read on another device is above the line', (
      tester,
    ) async {
      await withChat(tester, read: 30, unread: 0, (chat, conversation) async {
        await open(tester, chat, conversation);
        await readElsewhere(tester, chat, conversation, at: 500036);
        await receiveAll(tester, chat, missed(0, 37), at: 500000);
        await tester.pumpAndSettle();
        expect(line, findsNothing);
        expect(shown('missed 36'), findsOneWidget);

        await receiveAll(tester, chat, missed(37, 40), at: 500037);
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(line).dy,
          inInclusiveRange(
            tester.getTopLeft(shown('missed 36')).dy,
            tester.getTopLeft(shown('missed 37')).dy,
          ),
        );
      });
    });
  });

  group('once the app is back', () {
    testWidgets('the first message that came meanwhile shows under the line', (
      tester,
    ) async {
      await withChat(tester, read: 30, unread: 3, (chat, conversation) async {
        await open(tester, chat, conversation);
        expect(shown('unread 2'), findsOneWidget);

        leave(tester);
        await receiveAll(tester, chat, missed(0, 40));
        expect(chat.unreadOf(conversation), 40);
        await comeBack(tester);
        expect(chat.unreadOf(conversation), 0);
        expect(line.hitTestable(), findsOneWidget);
        expect(shown('missed 0'), findsOneWidget);
        expect(shown('unread 2'), findsNothing);
        expect(shown('missed 39'), findsNothing);

        await tester.tap(wayBack);
        await tester.pumpAndSettle();
        expect(shown('missed 39'), findsOneWidget);
      });
    });

    testWidgets('the latest message stays on the screen when what came '
        'meanwhile fits', (tester) async {
      await withChat(tester, read: 30, unread: 0, (chat, conversation) async {
        await open(tester, chat, conversation);
        leave(tester);
        await receiveAll(tester, chat, missed(0, 3));
        await comeBack(tester);
        expect(line.hitTestable(), findsOneWidget);
        expect(shown('answer'), findsOneWidget);
        expect(shown('missed 2'), findsOneWidget);
        expect(wayBack, findsNothing);
      });
    });

    testWidgets('nothing moves without a new message', (tester) async {
      await withChat(tester, read: 30, unread: 3, (chat, conversation) async {
        await open(tester, chat, conversation);
        final at = tester.getTopLeft(shown('unread 0'));
        leave(tester);
        await comeBack(tester);
        expect(line.hitTestable(), findsOneWidget);
        expect(tester.getTopLeft(shown('unread 0')), at);
      });
    });

    testWidgets('nothing moves for who reads further up', (tester) async {
      await withChat(tester, read: 60, unread: 0, (chat, conversation) async {
        await open(tester, chat, conversation);
        await tester.drag(find.byType(CustomScrollView), const Offset(0, 900));
        await tester.pumpAndSettle();
        final read = tester
            .widgetList<Text>(find.textContaining('read ').hitTestable())
            .map((text) => text.data)
            .nonNulls
            .first;
        final at = tester.getTopLeft(shown(read));

        leave(tester);
        await receiveAll(tester, chat, missed(0, 40));
        await comeBack(tester);
        expect(tester.getTopLeft(shown(read)), at);
        await receiveAll(tester, chat, missed(40, 50));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(shown(read)), at);

        await tester.scrollUntilVisible(
          line,
          -200,
          scrollable: find
              .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        expect(
          tester.getTopLeft(line).dy,
          lessThan(tester.getTopLeft(find.text('missed 0')).dy),
        );
        await tester.tap(wayBack);
        await tester.pumpAndSettle();
        expect(shown('missed 49'), findsOneWidget);
      });
    });

    testWidgets('what the relays kept meanwhile shows under the line too, '
        'whichever comes first', (tester) async {
      await withChat(tester, read: 30, unread: 0, (chat, conversation) async {
        await open(tester, chat, conversation);
        leave(tester);
        await comeBack(tester);
        expect(line, findsNothing);

        await receiveAll(tester, chat, ['missed 40'], at: 200040);
        await tester.pumpAndSettle();
        expect(line.hitTestable(), findsOneWidget);
        expect(shown('missed 40'), findsOneWidget);

        await receiveAll(tester, chat, missed(10, 40), at: 200010);
        await tester.pumpAndSettle();
        expect(line.hitTestable(), findsOneWidget);
        expect(shown('missed 10'), findsOneWidget);
        expect(shown('missed 40'), findsNothing);

        await receiveAll(tester, chat, missed(0, 10), at: 200000);
        await tester.pumpAndSettle();
        expect(line.hitTestable(), findsOneWidget);
        expect(shown('missed 0'), findsOneWidget);
        expect(shown('answer'), findsNothing);
      });
    });

    testWidgets('what the user answered from another device is read', (
      tester,
    ) async {
      await withChat(tester, read: 30, unread: 0, (chat, conversation) async {
        await open(tester, chat, conversation);
        leave(tester);
        await comeBack(tester);
        await receiveAll(tester, chat, missed(0, 30), at: 300000);
        await tester.pumpAndSettle();
        expect(shown('missed 0'), findsOneWidget);

        await receiveAll(
          tester,
          chat,
          ['from elsewhere'],
          from: me,
          at: 300030,
        );
        await receiveAll(tester, chat, missed(31, 33), at: 300031);
        await tester.pumpAndSettle();
        expect(line.hitTestable(), findsOneWidget);
        expect(shown('from elsewhere'), findsOneWidget);
        expect(shown('missed 32'), findsOneWidget);
        expect(
          tester.getTopLeft(line).dy,
          inInclusiveRange(
            tester.getTopLeft(shown('from elsewhere')).dy,
            tester.getTopLeft(shown('missed 31')).dy,
          ),
        );
      });
    });

    testWidgets('no line is drawn above what is sent from then on, nor above '
        'what comes later', (tester) async {
      await withChat(tester, read: 30, unread: 0, (chat, conversation) async {
        await open(tester, chat, conversation);
        leave(tester);
        await comeBack(tester);
        await receiveAll(tester, chat, ['just sent'], at: soon());
        await tester.pumpAndSettle();
        expect(shown('just sent'), findsOneWidget);
        expect(line, findsNothing);

        await tester.pump(const Duration(minutes: 1));
        await receive(tester, chat, 'late');
        await tester.pumpAndSettle();
        expect(find.text('late'), findsOneWidget);
        expect(line, findsNothing);
      });
    });
  });

  testWidgets('messages that come under what the user reads do not move it, '
      'and what they send brings them back to the latest', (tester) async {
    await withChat(tester, read: 60, unread: 0, (chat, conversation) async {
      await open(tester, chat, conversation);
      await tester.pump(const Duration(minutes: 1));
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 900));
      await tester.pumpAndSettle();
      expect(wayBack, findsOneWidget);
      final read = tester
          .widgetList<Text>(find.textContaining('read ').hitTestable())
          .map((text) => text.data)
          .nonNulls
          .first;
      final at = tester.getTopLeft(shown(read));
      await receiveAll(tester, chat, missed(0, 5));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(shown(read)), at);
      expect(line, findsNothing);

      await tester.tap(wayBack);
      await tester.pumpAndSettle();
      expect(shown('missed 4'), findsOneWidget);
      expect(wayBack, findsNothing);

      await tester.drag(find.byType(CustomScrollView), const Offset(0, 900));
      await tester.pumpAndSettle();
      expect(shown('missed 4'), findsNothing);
      await tester.enterText(find.byType(TextField), 'mine');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      for (var i = 0; i < 100 && conversation.last?.content != 'mine'; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(shown('mine'), findsOneWidget);
      expect(wayBack, findsNothing);
    });
  });

  group('the way back to the latest message', () {
    for (final (name, up) in [('near', 900.0), ('far', 4000.0)]) {
      testWidgets('shows for who scrolled up by hand, $name', (tester) async {
        await withChat(tester, read: 120, unread: 0, (
          chat,
          conversation,
        ) async {
          await open(tester, chat, conversation);
          await scrollUp(tester, 100);
          expect(wayBack, findsNothing);
          await scrollUp(tester, up);
          expect(shown('answer'), findsNothing);
          expect(wayBack, findsOneWidget);
          expect(anyCount, findsNothing);

          await tester.tap(wayBack);
          await tester.pumpAndSettle();
          expect(shown('answer'), findsOneWidget);
          expect(wayBack, findsNothing);
        });
      });
    }

    testWidgets('counts what came from the others meanwhile', (tester) async {
      await withChat(tester, read: 60, unread: 0, (chat, conversation) async {
        final semantics = tester.ensureSemantics();
        await open(tester, chat, conversation);
        await tester.pump(const Duration(minutes: 1));
        await receive(tester, chat, 'seen');
        await tester.pumpAndSettle();
        await scrollUp(tester, 1500);
        expect(anyCount, findsNothing);

        await receive(tester, chat, 'first');
        await tester.pumpAndSettle();
        expect(wayBackWith(1), findsOneWidget);
        await receiveAll(tester, chat, ['from elsewhere'], from: me);
        await receiveAll(tester, chat, ['second', 'third']);
        await tester.pumpAndSettle();
        expect(wayBackWith(3), findsOneWidget);
        expect(
          tester.getSemantics(wayBack),
          isSemantics(label: '3 unread', isLiveRegion: true, isButton: true),
        );
        semantics.dispose();

        await tester.tap(wayBack);
        await tester.pumpAndSettle();
        expect(shown('third'), findsOneWidget);
        expect(wayBack, findsNothing);
        await scrollUp(tester, 900);
        expect(wayBack, findsOneWidget);
        expect(anyCount, findsNothing);
      });
    });

    testWidgets('counts again from zero once the user scrolled down to it', (
      tester,
    ) async {
      await withChat(tester, read: 60, unread: 0, (chat, conversation) async {
        await open(tester, chat, conversation);
        await tester.pump(const Duration(minutes: 1));
        await scrollUp(tester, 900);
        await receiveAll(tester, chat, ['first', 'second']);
        await tester.pumpAndSettle();
        expect(wayBackWith(2), findsOneWidget);

        await scrollUp(tester, -3000);
        expect(shown('second'), findsOneWidget);
        expect(wayBack, findsNothing);
        await scrollUp(tester, 900);
        expect(wayBack, findsOneWidget);
        expect(anyCount, findsNothing);
        await receive(tester, chat, 'third');
        await tester.pumpAndSettle();
        expect(wayBackWith(1), findsOneWidget);
      });
    });

    testWidgets('does not count what the line tells of', (tester) async {
      await withChat(tester, read: 30, unread: 0, (chat, conversation) async {
        await open(tester, chat, conversation);
        await receiveAll(tester, chat, missed(10, 30), at: 600010);
        await tester.pumpAndSettle();
        await receiveAll(tester, chat, missed(30, 40), at: 600030);
        await receiveAll(tester, chat, missed(0, 10), at: 600000);
        await tester.pumpAndSettle();
        expect(shown('missed 0'), findsOneWidget);
        expect(wayBack, findsOneWidget);
        expect(anyCount, findsNothing);

        await receiveAll(tester, chat, ['just sent'], at: soon());
        await tester.pumpAndSettle();
        expect(wayBackWith(1), findsOneWidget);
      });
    });

    testWidgets('counts nothing at a search result until a message comes', (
      tester,
    ) async {
      await withChat(tester, read: 60, unread: 0, (chat, conversation) async {
        final found = conversation.messages.firstWhere(
          (message) => message.content == 'read 15',
        );
        await open(tester, chat, conversation, target: MessageTarget(found.id));
        expect(wayBack, findsOneWidget);
        expect(anyCount, findsNothing);
        await receive(tester, chat, 'new');
        await tester.pumpAndSettle();
        expect(shown('read 15'), findsOneWidget);
        expect(wayBackWith(1), findsOneWidget);
      });
    });
  });
}
