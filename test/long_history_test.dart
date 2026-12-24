import 'dart:async';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/link_previews.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

import 'local_chat.dart';
import 'local_only.dart';

class _Services implements Services {
  @override
  final LinkPreviews? linkPreviews = null;

  @override
  final Profiles profiles = Profiles(NoProfile());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const count = 900;
  late MockRelay relay;
  late ChatService chat;
  late Future<void> Function() close;
  late Conversation conversation;

  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(done(), isTrue);
  }

  /// Opens the app of a user who wrote [count] messages to someone.
  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    HttpOverrides.global = LocalOnly();
    FlutterSecureStorage.setMockInitialValues({});
    const factory = Bip340SignerFactory();
    final me = factory.createWithNewKeyPair();
    final bob = factory.createWithNewKeyPair().publicKey;
    final store = SqliteLocalStore.inMemory();
    final rumors = [
      for (var at = 0; at < count; at++)
        Nip01Event(
          pubkey: me.publicKey,
          kind: kChatMessageKind,
          tags: [
            ['p', bob],
          ],
          content: at == 7 ? 'the needle' : 'message $at.',
          createdAt: 1767225600 + at * 60,
        ),
    ];
    relay = MockRelay();
    await tester.runAsync(() async {
      await store.write(Tables.messages, {
        for (final rumor in rumors) rumor.id: rumor.toJsonString(),
      });
      await relay.start();
      (chat, close) = await openChat(relay, identity: me, store: store);
      await chat.start();
      // without any, a notice takes the place of the list
      await chat.publishDmRelays([relay.url]);
    });
    conversation = chat.conversations.single;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(
          session: Session(_Services(), me)..chat = chat,
          links: NostrLinks(),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> finish(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(tester, () => closed);
    await tester.runAsync(relay.stop);
  }

  testWidgets('scrolling up reads the messages of long ago', (tester) async {
    await open(tester);
    await tester.tap(find.text('You: message ${count - 1}.'));
    await tester.pump();
    await tester.pump();
    expect(find.text('message ${count - 1}.'), findsOneWidget);
    expect(conversation.isWhole, isFalse);

    final first = find.text('message 0.');
    for (var i = 0; i < 100 && first.evaluate().isEmpty; i++) {
      await tester.fling(
        find.descendant(
          of: find.byType(ChatView),
          matching: find.byType(CustomScrollView),
        ),
        const Offset(0, 600),
        8000,
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(seconds: 1));
    }
    expect(first, findsOneWidget);
    expect(conversation.isWhole, isTrue);
    await finish(tester);
  });

  testWidgets('a search finds a message of long ago, and opens the '
      'conversation there', (tester) async {
    await open(tester);
    expect(conversation.messages.length, lessThan(count));
    await tester.enterText(
      find.widgetWithIcon(TextField, Icons.search),
      'needle',
    );
    final found = find.text('You: the needle', findRichText: true);
    await until(tester, () => found.evaluate().isNotEmpty);

    await tester.tap(found);
    await until(tester, () => find.text('the needle').evaluate().isNotEmpty);
    expect(find.text('message 6.'), findsOneWidget);
    await finish(tester);
  });
}
