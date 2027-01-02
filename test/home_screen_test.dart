import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:android_file_picker/android_file_picker.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:iolite/src/allowlist.dart';
import 'package:iolite/src/link_previews.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/storage/asked_files.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/edit_profile_screen.dart';
import 'package:iolite/src/ui/file_widgets.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_camera.dart';
import 'fake_picker.dart';
import 'fake_profile_editor.dart';
import 'local_chat.dart';
import 'silent_pictures.dart';

class _Named implements MetadataFetcher {
  final String profileName;

  _Named(this.profileName);

  @override
  Stream<Nip01Event> watch(String pubkey) => Stream.value(
    Nip01Event(
      pubkey: pubkey,
      kind: 0,
      tags: const [],
      content: jsonEncode({'name': profileName}),
    ),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Everyone has a picture of their own, and no name.
class _Pictured implements MetadataFetcher {
  static String urlOf(String pubkey) => 'https://pictures.test/$pubkey.png';

  @override
  Stream<Nip01Event> watch(String pubkey) => Stream.value(
    Nip01Event(
      pubkey: pubkey,
      kind: 0,
      tags: const [],
      content: jsonEncode({'picture': urlOf(pubkey)}),
    ),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Services implements Services {
  @override
  final LinkPreviews? linkPreviews = null;

  @override
  final Profiles profiles;

  _Services(this.profiles);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('a search finds a message by its text and a conversation by '
      'its name', (tester) async {
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    final far = '${'so many words before it ' * 5}the needle, then the rest';
    await tester.runAsync(() async {
      await chat.send({chat.me}, 'Un café demain ?');
      await chat.send({chat.me}, far);
    });
    final session = Session(_Services(Profiles(_Named('Zoé'))), chat.identity)
      ..chat = chat;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(session: session, links: NostrLinks()),
      ),
    );
    await tester.pump();
    expect(find.text('Pick a conversation.'), findsOneWidget);
    final field = find.widgetWithIcon(TextField, Icons.search);
    Finder found(String text) => find.text(text, findRichText: true);

    await tester.enterText(field, 'CAFE');
    await tester.pump();
    expect(find.text('Conversations'), findsNothing);
    expect(found('You: Un café demain ?'), findsOneWidget);

    // the conversation opens at the message
    await tester.tap(found('You: Un café demain ?'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Pick a conversation.'), findsNothing);
    expect(find.text('Un café demain ?'), findsOneWidget);

    // a word far in the text shows in what the result quotes
    await tester.enterText(field, 'needle');
    await tester.pump();
    expect(
      found('You: ...before it the needle, then the rest'),
      findsOneWidget,
    );

    await tester.enterText(field, 'zoe');
    await tester.pump();
    expect(find.text('Conversations'), findsOneWidget);
    // the title of the screen, and no message found
    expect(find.text('Messages'), findsOneWidget);

    await tester.enterText(field, 'notes');
    await tester.pump();
    expect(find.text('Conversations'), findsOneWidget);

    // the conversation is with the user, whose npub holds each of these
    final npub = Npub(chat.me).encode();
    for (final inside in npub.substring(5).split('').toSet()) {
      if ('zoe, notes to yourself'.contains(inside)) continue;
      await tester.enterText(field, inside);
      await tester.pump();
      expect(find.text('Conversations'), findsNothing, reason: inside);
    }
    await tester.enterText(field, 'nostr:$npub');
    await tester.pump();
    expect(find.text('Conversations'), findsOneWidget);

    await tester.enterText(field, 'cafe hiver');
    await tester.pump();
    expect(find.text('Nothing found for "cafe hiver".'), findsOneWidget);

    await tester.tap(find.byTooltip('Clear the search'));
    await tester.pump();
    expect(find.textContaining('Nothing found'), findsNothing);
    expect(find.byTooltip('Clear the search'), findsNothing);
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('the npub of someone new finds them, and a tap opens the '
      'conversation', (tester) async {
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final bob = const Bip340SignerFactory().createWithNewKeyPair().publicKey;
    // what it tells the screens waits on a timer out of the time of the test
    Future<void> send(String to, String text) => tester.runAsync(() async {
      await chat.send({to}, text);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await send(chat.me, 'a note');
    final session = Session(_Services(Profiles(_Named('Zoé'))), chat.identity)
      ..chat = chat;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(session: session, links: NostrLinks()),
      ),
    );
    await tester.pumpAndSettle();

    final search = find.widgetWithIcon(TextField, Icons.search);
    final npub = Npub(bob).encode();
    await tester.enterText(search, npub.substring(0, 40));
    await tester.pumpAndSettle();
    expect(find.textContaining('Nothing found'), findsOneWidget);

    await tester.enterText(search, npub);
    await tester.pumpAndSettle();
    expect(find.textContaining('Nothing found'), findsNothing);
    expect(find.text('New conversation'), findsOneWidget);
    expect(find.text('Conversations'), findsNothing);
    final tile = find.widgetWithText(ListTile, 'Zoé');
    expect(
      find.descendant(of: tile, matching: find.text(shortNpub(bob))),
      findsOneWidget,
    );
    expect(find.byType(ChatView), findsNothing, reason: 'only a tap opens it');

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.byType(ChatView), findsOneWidget);
    expect(tester.widget<ListTile>(tile).selected, isTrue);

    // once written to, they are found as anyone else
    await send(bob, 'hello');
    await tester.pumpAndSettle();
    expect(find.text('New conversation'), findsNothing);
    expect(find.text('Conversations'), findsOneWidget);
    expect(find.text('You: hello'), findsOneWidget);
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
  });

  testWidgets('someone goes by the name the user gives them, until it is '
      'taken away', (tester) async {
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final bob = const Bip340SignerFactory().createWithNewKeyPair().publicKey;
    await tester.runAsync(() async {
      await chat.send({bob}, 'Hello nostr:${Npub(bob).encode()}');
      // what it tells the screens waits on a timer out of the time of the test
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    final session = Session(_Services(Profiles(_Named('Zoé'))), chat.identity)
      ..chat = chat;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(session: session, links: NostrLinks()),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> openFrom(Finder tile) async {
      await tester.longPress(tile);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Name and note'));
      await tester.pumpAndSettle();
    }

    final name = find.widgetWithText(TextField, 'Name');
    final note = find.widgetWithText(TextField, 'Note');
    Future<void> save() async {
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
    }

    expect(find.text('You: Hello Zoé'), findsOneWidget);
    await openFrom(find.text('Zoé'));
    expect(find.text('Public name: Zoé'), findsOneWidget);
    final copied = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    expect(find.text(shortNpub(bob)), findsOneWidget);
    await tester.tap(find.byTooltip('Copy npub'));
    await tester.pump();
    expect(copied, [Npub(bob).encode()]);
    expect(find.byTooltip('Copied'), findsOneWidget);
    await tester.enterText(name, 'Uncle Marc');
    await tester.enterText(note, 'Met in Lisbon');
    await save();
    expect(find.text('You: Hello Uncle Marc'), findsOneWidget);
    expect(find.text('Zoé'), findsNothing);
    await tester.tap(find.text('Uncle Marc'));
    await tester.pumpAndSettle();
    expect(find.text('Uncle Marc'), findsNWidgets(2), reason: 'and its title');

    final search = find.widgetWithIcon(TextField, Icons.search);
    for (final words in ['marc', 'zoe']) {
      await tester.enterText(search, words);
      await tester.pumpAndSettle();
      expect(find.text('Conversations'), findsOneWidget, reason: words);
    }
    await tester.tap(find.byTooltip('Clear the search'));
    await tester.pumpAndSettle();

    await openFrom(find.text('Uncle Marc').first);
    expect(find.text('Public name: Zoé'), findsOneWidget);
    expect(find.text('Met in Lisbon'), findsOneWidget);
    await tester.enterText(name, '');
    await save();
    expect(find.text('Uncle Marc'), findsNothing);
    expect(find.text('Zoé'), findsNWidgets(2));
    expect(chat.noteOn(bob), 'Met in Lisbon');
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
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
  });

  testWidgets('what strangers write waits apart from the other '
      'conversations', (tester) async {
    tester.view.physicalSize = const Size(400, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final (bob, closeBob) = (await tester.runAsync(() => openChat(relay)))!;
    final (carol, closeCarol) = (await tester.runAsync(() => openChat(relay)))!;
    await tester.runAsync(() async {
      await chat.start();
      await chat.publishDmRelays([relay.url]);
      await bob.start();
      await carol.start();
      await bob.send({chat.me}, 'hello stranger');
    });
    await until(() => chat.conversations.isNotEmpty);
    final pictures = SilentPictures();
    final session = Session(_Services(Profiles(_Pictured())), chat.identity)
      ..chat = chat;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(session: session, links: NostrLinks()),
      ),
    );
    await tester.pump();
    // nothing else to show: a newcomer reads it at once
    expect(find.text('Message requests'), findsOneWidget);
    expect(find.text('hello stranger'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(pictures.asked, [_Pictured.urlOf(chat.me)]);

    await tester.runAsync(() => chat.send({chat.me}, 'a note'));
    await until(() => find.text('You: a note').evaluate().isNotEmpty);
    expect(find.text('hello stranger'), findsNothing);
    expect(find.text('1 request'), findsOneWidget);

    await tester.tap(find.text('Message requests'));
    await tester.pumpAndSettle();
    expect(find.text('hello stranger'), findsOneWidget);
    expect(find.text('You: a note'), findsNothing);

    // the system back button leaves the requests, not the app
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('You: a note'), findsOneWidget);

    await tester.tap(find.text('Message requests'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Delete all'), findsNothing);
    await tester.runAsync(() => carol.send({chat.me}, 'hello too'));
    await until(() => find.text('hello too').evaluate().isNotEmpty);

    // the title fits next to the button, in the column of a wide window too
    tester.view.physicalSize = const Size(1000, 700);
    await tester.pumpAndSettle();
    expect(
      tester
          .renderObject<RenderParagraph>(find.text('Requests'))
          .didExceedMaxLines,
      isFalse,
    );
    tester.view.physicalSize = const Size(400, 700);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Delete all'));
    await tester.pumpAndSettle();
    expect(find.text('Delete these 2 requests?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await until(() => find.text('hello stranger').evaluate().isEmpty);
    await tester.pumpAndSettle();
    expect(find.text('Message requests'), findsNothing);
    expect(find.text('You: a note'), findsOneWidget);

    await tester.runAsync(() => bob.send({chat.me}, 'me again'));
    await until(() => find.text('1 request').evaluate().isNotEmpty);
    await tester.tap(find.text('Message requests'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('me again'));
    await tester.pumpAndSettle();
    expect(pictures.asked, [_Pictured.urlOf(chat.me)]);
    await tester.tap(find.widgetWithText(FilledButton, 'Accept'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Message requests'), findsNothing);
    expect(find.text('You: a note'), findsOneWidget);
    expect(find.text('me again'), findsOneWidget);
    expect(pictures.asked, [chat.me, bob.me].map(_Pictured.urlOf));
    pictures.stop();

    await tester.longPress(find.text('You: a note'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete the conversation'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await until(() => find.text('You: a note').evaluate().isEmpty);
    expect(chat.conversations, hasLength(1));
    expect(tester.takeException(), isNull);

    for (final close in [close, closeBob, closeCarol]) {
      var closed = false;
      unawaited(close().whenComplete(() => closed = true));
      await until(() => closed);
    }
    await tester.runAsync(relay.stop);
  });

  testWidgets('the requests of people on the allowlist come first', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final (bob, closeBob) = (await tester.runAsync(() => openChat(relay)))!;
    final (carol, closeCarol) = (await tester.runAsync(() => openChat(relay)))!;
    await tester.runAsync(() async {
      for (final someone in [chat, bob, carol]) {
        await someone.start();
        await someone.publishDmRelays([relay.url]);
      }
      await bob.send({chat.me}, 'from bob');
    });
    await until(() => chat.conversations.length == 1);
    // the time of a message has no more than the second
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await carol.send({chat.me}, 'from carol');
      await carol.send({chat.me, bob.me}, 'from carol, who names bob');
    });
    await until(() => chat.conversations.length == 3);

    final store = SqliteLocalStore.inMemory();
    final allowlist = Allowlist(
      store: store,
      client: MockClient((_) async => http.Response('${bob.me}\n', 200)),
      source: Uri.parse('https://list.test/pubkeys.txt'),
    );
    final session = Session(_Services(Profiles(NoProfile())), chat.identity)
      ..chat = chat;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(
          session: session,
          links: NostrLinks(),
          allowlist: allowlist,
        ),
      ),
    );
    await tester.pump();
    double topOf(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(topOf('from bob'), greaterThan(topOf('from carol')));
    expect(find.text('Good reputation'), findsNothing);

    await tester.runAsync(allowlist.keepUp);
    await tester.pump();
    expect(topOf('from bob'), lessThan(topOf('from carol')));
    expect(topOf('from bob'), lessThan(topOf('from carol, who names bob')));
    expect(
      find.descendant(
        of: find.widgetWithText(ListTile, 'from bob'),
        matching: find.text('Good reputation'),
      ),
      findsOneWidget,
    );
    expect(find.text('Good reputation'), findsOneWidget);

    // the request itself says it again, and where it comes from once asked
    await tester.tap(find.text('from bob'));
    await until(() => find.text('Accept').evaluate().isNotEmpty);
    expect(find.text('Good reputation'), findsOneWidget);
    expect(find.textContaining('nostr-allowlist'), findsNothing);
    await tester.tap(find.text('Details'));
    await tester.pump();
    expect(find.textContaining('nostr-allowlist'), findsOneWidget);
    await tester.pageBack();
    await until(() => find.text('Accept').evaluate().isEmpty);

    // of a group, it does not speak for everyone there
    const ofGroup = 'Someone with a good reputation writes here';
    expect(find.text(ofGroup), findsNothing);
    await tester.runAsync(() => bob.send({chat.me, carol.me}, 'bob, to both'));
    await until(() => find.text(ofGroup).evaluate().isNotEmpty);
    expect(
      find.descendant(
        of: find.widgetWithText(ListTile, 'bob, to both'),
        matching: find.text(ofGroup),
      ),
      findsOneWidget,
    );
    expect(find.text('Good reputation'), findsOneWidget);

    // still a stranger until the user accepts them
    expect(chat.isStranger(bob.me), isTrue);
    expect(chat.known, isNot(contains(bob.me)));
    chat.accept(chat.conversationWith({bob.me}));
    await until(() => find.text('1 request').evaluate().isNotEmpty);
    expect(find.text('from bob'), findsOneWidget);
    expect(find.text('Good reputation'), findsNothing);
    expect(find.text(ofGroup), findsNothing);
    expect(tester.takeException(), isNull);

    for (final close in [close, closeBob, closeCarol]) {
      var closed = false;
      unawaited(close().whenComplete(() => closed = true));
      await until(() => closed);
    }
    await tester.runAsync(store.close);
    await tester.runAsync(relay.stop);
  });

  testWidgets('a conversation is pinned, muted and archived from its menu', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final (bob, closeBob) = (await tester.runAsync(() => openChat(relay)))!;
    await tester.runAsync(() async {
      await chat.start();
      await chat.publishDmRelays([relay.url]);
      await bob.start();
      await chat.send({chat.me}, 'a note');
      // the list orders by the second
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await bob.send({chat.me}, 'from bob');
    });
    await until(() => chat.conversations.length == 2);
    chat.accept(chat.conversationWith({bob.me}));
    final session = Session(_Services(Profiles(NoProfile())), chat.identity)
      ..chat = chat;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(session: session, links: NostrLinks()),
      ),
    );
    await tester.pump();
    bool isAbove(String one, String other) =>
        tester.getTopLeft(find.text(one)).dy <
        tester.getTopLeft(find.text(other)).dy;
    // the chat tells of a change on a timer, which may run on either clock
    Future<void> settle() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
    }

    Future<void> pick(String shown, String entry) async {
      await tester.longPress(find.text(shown));
      await tester.pumpAndSettle();
      await tester.tap(find.text(entry));
      await settle();
    }

    expect(isAbove('from bob', 'You: a note'), isTrue);

    await pick('You: a note', 'Pin');
    expect(isAbove('You: a note', 'from bob'), isTrue);
    expect(find.byIcon(Icons.push_pin_outlined), findsOneWidget);

    await pick('You: a note', 'Mute notifications');
    await tester.tap(find.text('8 hours'));
    await settle();
    expect(chat.isMuted(chat.conversationWith({chat.me}).id), isTrue);
    expect(find.byIcon(Icons.notifications_off_outlined), findsOneWidget);

    await pick('from bob', 'Archive');
    expect(find.text('from bob'), findsNothing);
    expect(find.text('Archived conversations'), findsOneWidget);
    expect(find.text('1 conversation'), findsOneWidget);
    await tester.tap(find.text('Archived conversations'));
    await tester.pumpAndSettle();
    expect(find.text('from bob'), findsOneWidget);
    expect(find.text('You: a note'), findsNothing);
    // the system back button leaves the archive, not the app
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('You: a note'), findsOneWidget);

    // a new message brings it back
    await tester.runAsync(() => bob.send({chat.me}, 'again'));
    await until(() => find.text('again').evaluate().isNotEmpty);
    expect(find.text('Archived conversations'), findsNothing);
    expect(isAbove('You: a note', 'again'), isTrue);

    await pick('You: a note', 'Unmute notifications');
    expect(find.byIcon(Icons.notifications_off_outlined), findsNothing);
    await pick('You: a note', 'Unpin');
    expect(isAbove('again', 'You: a note'), isTrue);
    expect(tester.takeException(), isNull);

    for (final close in [close, closeBob]) {
      var closed = false;
      unawaited(close().whenComplete(() => closed = true));
      await until(() => closed);
    }
    await tester.runAsync(relay.stop);
  });

  testWidgets('the open conversation follows the width of the window, as the '
      'user left it', (tester) async {
    const narrow = Size(400, 700), wide = Size(1000, 700);
    tester.view.physicalSize = narrow;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    Future<void> resize(Size size) async {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    await tester.runAsync(() async {
      await chat.start();
      await chat.publishDmRelays([relay.url]);
      await chat.send({chat.me}, 'a note');
    });
    final session = Session(_Services(Profiles(_Named('Zoé'))), chat.identity)
      ..chat = chat;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(session: session, links: NostrLinks()),
      ),
    );
    await until(() => find.text('You: a note').evaluate().isNotEmpty);

    final list = find.text('Messages');
    final field = find.descendant(
      of: find.byType(ChatView),
      matching: find.byType(TextField),
    );
    bool isTyping() =>
        tester.widget<TextField>(field).focusNode!.hasPrimaryFocus;

    // nothing is open: the list alone, whatever the width
    await resize(wide);
    await resize(narrow);
    expect(find.byType(ChatView), findsNothing);
    expect(list, findsOneWidget);

    await tester.tap(find.text('You: a note'));
    await tester.pumpAndSettle();
    await tester.enterText(field, 'half a tho');
    final state = tester.state(find.byType(ChatView));
    expect(find.byType(BackButton), findsOneWidget);
    expect(list, findsNothing);
    expect(isTyping(), isTrue);

    await resize(wide);
    expect(list, findsOneWidget);
    expect(find.byType(BackButton), findsNothing);
    expect(tester.state(find.byType(ChatView)), same(state));
    expect(isTyping(), isTrue);

    await resize(narrow);
    expect(list, findsNothing);
    expect(find.byType(BackButton), findsOneWidget);
    expect(tester.state(find.byType(ChatView)), same(state));
    expect(isTyping(), isTrue);
    expect(find.text('half a tho'), findsOneWidget);

    // what is over the conversation stays there
    await tester.tap(find.byTooltip('Conversation actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete the conversation'));
    await tester.pumpAndSettle();
    final cancel = find.widgetWithText(TextButton, 'Cancel');
    for (final size in [wide, narrow, wide, narrow]) {
      await resize(size);
      expect(cancel, findsOneWidget);
      expect(tester.state(find.byType(ChatView)), same(state));
    }
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(ChatView)), same(state));

    // the back button leaves the conversation, not the app
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(ChatView), findsNothing);
    expect(list, findsOneWidget);
    await resize(wide);
    expect(find.byType(ChatView), findsNothing);

    // opened next to the list, then deleted on a screen of its own
    await tester.tap(find.textContaining('half a tho'));
    await tester.pumpAndSettle();
    await resize(narrow);
    expect(find.byType(BackButton), findsOneWidget);
    await tester.tap(find.byTooltip('Conversation actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete the conversation'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await until(() => find.byType(ChatView).evaluate().isEmpty);
    await tester.pumpAndSettle();
    expect(list, findsOneWidget);
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('two people who go by the same name show their npub', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final (bob, closeBob) = (await tester.runAsync(() => openChat(relay)))!;
    final (carol, closeCarol) = (await tester.runAsync(() => openChat(relay)))!;
    await tester.runAsync(() async {
      await chat.start();
      await chat.publishDmRelays([relay.url]);
      await bob.start();
      await bob.publishDmRelays([relay.url]);
      await carol.start();
      await carol.publishDmRelays([relay.url]);
      await chat.send({bob.me}, 'hello');
    });
    final session = Session(_Services(Profiles(_Named('Zoé'))), chat.identity)
      ..chat = chat;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(session: session, links: NostrLinks()),
      ),
    );
    await until(() => find.text('Zoé').evaluate().isNotEmpty);
    expect(find.text(shortNpub(bob.me)), findsNothing);

    // the user goes by it too, but not their notes
    await tester.runAsync(() => chat.send({chat.me}, 'a note'));
    await until(() => find.text('Notes to yourself').evaluate().isNotEmpty);
    expect(find.text(shortNpub(bob.me)), findsNothing);
    expect(find.text(shortNpub(chat.me)), findsNothing);

    await tester.runAsync(() => chat.send({carol.me}, 'hello'));
    await until(() => find.text('Zoé').evaluate().length == 2);
    expect(find.text(shortNpub(bob.me)), findsOneWidget);
    expect(find.text(shortNpub(carol.me)), findsOneWidget);
    expect(find.text(shortNpub(chat.me)), findsNothing);
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(340, 700);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pump();
    expect(tester.takeException(), isNull);
    for (final pubkey in [bob.me, carol.me]) {
      final npub = find.text(shortNpub(pubkey));
      final name = find.descendant(
        of: find.ancestor(of: npub, matching: find.byType(ListTile)),
        matching: find.text('Zoé'),
      );
      expect(
        tester.getTopLeft(npub).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(name).dy),
      );
    }

    for (final close in [close, closeBob, closeCarol]) {
      var closed = false;
      unawaited(close().whenComplete(() => closed = true));
      await until(() => closed);
    }
    await tester.runAsync(relay.stop);
  });

  final given = ValueVariant({
    'a photo taken',
    'files picked',
    'a picture for the profile',
  });
  testWidgets('what is given while Android ended iolite is there again '
      'once it opens', (tester) async {
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final cameraBefore = ImagePickerPlatform.instance;
    final pickerBefore = FilePickerPlatform.instance;
    final camera = FakeCamera();
    final picker = FakePicker();
    ImagePickerPlatform.instance = camera;
    FilePickerPlatform.instance = picker;
    addTearDown(() {
      ImagePickerPlatform.instance = cameraBefore;
      FilePickerPlatform.instance = pickerBefore;
    });

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(done(), isTrue);
    }

    final folder = Directory.systemTemp.createTempSync('taken');
    addTearDown(() => folder.deleteSync(recursive: true));
    final photo = File('test/fixtures/photo.jpg')
        .copySync('${folder.path}/taken.jpg');
    final isPhoto = given.currentValue == 'a photo taken';
    final isProfile = given.currentValue == 'a picture for the profile';
    if (isPhoto) {
      camera.lost = XFile(photo.path);
    } else {
      picker.lost = LostFilePickerResult(
        files: FakePicker.files([photo.path, if (!isProfile) photo.path]),
      );
    }
    await tester.runAsync(() async {
      await chat.start();
      await chat.store.asked.put(
        isProfile ? const ForProfile('Zoé B.') : ForConversation({chat.me}),
      );
    });
    final session = Session(_Services(Profiles(_Named('Zoé'))), chat.identity)
      ..chat = chat
      ..profile = FakeProfileEditor();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(session: session, links: NostrLinks()),
      ),
    );
    if (isProfile) {
      await until(() => find.text('Remove the picture').evaluate().isNotEmpty);
      expect(find.widgetWithText(TextField, 'Zoé B.'), findsOneWidget);
    } else {
      final count = isPhoto ? 1 : 2;
      await until(() => find.byType(AttachmentBar).evaluate().length == count);
    }
    // the picker deletes its own copies
    expect(photo.existsSync(), !isPhoto);
    expect(await tester.runAsync(chat.store.asked.read), isNull);

    // a tablet turned on its side and back
    tester.view.physicalSize = const Size(400, 1400);
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(1000, 1400);
    await tester.pumpAndSettle();
    expect(
      find.byType(isProfile ? EditProfileScreen : ChatView),
      findsOneWidget,
    );
    expect(find.textContaining('could not'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  }, variant: given);

  final widths = ValueVariant({1000.0, 400.0});
  testWidgets('who has no conversation opens their notes in one tap', (
    tester,
  ) async {
    tester.view.physicalSize = Size(widths.currentValue!, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final session = Session(_Services(Profiles(_Named('Zoé'))), chat.identity)
      ..chat = chat;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(session: session, links: NostrLinks()),
      ),
    );
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'Notes to yourself'));
    await tester.pumpAndSettle();
    final view = find.byType(ChatView);
    expect(
      tester.widget<ChatView>(view).conversation,
      chat.conversationWith({chat.me}),
    );
    expect(
      find.descendant(of: view, matching: find.text('Notes to yourself')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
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
  }, variant: widths);

  testWidgets('the notices leave their place to the search on a phone on its '
      'side', (tester) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    await tester.runAsync(chat.start);
    final session = Session(_Services(Profiles(_Named('Zoé'))), chat.identity)
      ..chat = chat;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(session: session, links: NostrLinks()),
      ),
    );
    await tester.pump();
    final notice = find.textContaining('Nobody can write to you yet');
    expect(notice.hitTestable(), findsOneWidget);
    // with nobody written to yet, how to begin is under the notice
    await tester.scrollUntilVisible(find.text('Write to someone'), 50);
    expect(tester.takeException(), isNull);

    await tester.runAsync(() async {
      for (var i = 0; i < 12; i++) {
        await chat.send({chat.me}, 'message $i');
      }
    });
    final field = find.widgetWithIcon(TextField, Icons.search);
    await until(() => field.evaluate().isNotEmpty);
    bool isWhole(Finder finder) {
      final rect = tester.getRect(finder);
      return rect.top >= kToolbarHeight &&
          rect.bottom <= 360 - tester.view.viewInsets.bottom;
    }

    // the keyboard comes
    await tester.showKeyboard(field);
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(isWhole(field), isTrue);

    // what is found scrolls under the search, which stays
    await tester.enterText(field, 'message');
    await tester.pumpAndSettle();
    expect(isWhole(field), isTrue);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(isWhole(field), isTrue);
    expect(notice.hitTestable(), findsNothing);
    expect(find.byType(ListTile).hitTestable(), findsWidgets);

    await tester.enterText(field, 'nowhere');
    await tester.pumpAndSettle();
    expect(isWhole(field), isTrue);
    expect(find.text('Nothing found for "nowhere".'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('nothing of the list is under the notch of a phone on its '
      'side', (tester) async {
    tester.view.physicalSize = const Size(812, 375);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(left: 50, right: 50);
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    await tester.runAsync(() async {
      await chat.start();
      await chat.send({chat.me}, 'a note');
    });
    final session = Session(_Services(Profiles(_Named('Zoé'))), chat.identity)
      ..chat = chat;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(session: session, links: NostrLinks()),
      ),
    );
    final field = find.widgetWithIcon(TextField, Icons.search);
    await until(() => field.evaluate().isNotEmpty);
    void expectClear(Finder finder) {
      final rect = tester.getRect(finder);
      expect(rect.left, greaterThanOrEqualTo(50), reason: '$finder');
      expect(rect.right, lessThanOrEqualTo(812 - 50), reason: '$finder');
    }

    expectClear(find.byType(KeyMark));
    expectClear(find.widgetWithText(TextButton, 'Receive messages'));
    expectClear(field);

    await tester.enterText(field, 'zoe');
    await tester.pumpAndSettle();
    expectClear(find.text('Conversations'));
    await tester.enterText(field, 'nowhere ' * 30);
    await tester.pumpAndSettle();
    expectClear(find.textContaining('Nothing found'));
    await tester.enterText(field, '');

    await tester.runAsync(
      () async => chat.setArchived(chat.conversations.single, true),
    );
    final archive = find.text('Archived conversations');
    await until(() => archive.evaluate().isNotEmpty);
    await tester.ensureVisible(archive);
    await tester.tap(archive);
    await tester.pumpAndSettle();
    expectClear(find.textContaining('A new message'));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });
}
