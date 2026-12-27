import 'dart:async';
import 'dart:io';

import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip05/dostr_nip05.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/link_previews.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/people_search.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/shares.dart';
import 'package:iolite/src/storage/local_file.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/file_widgets.dart';
import 'package:iolite/src/ui/given_file.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

import 'local_chat.dart';

class _Services implements Services {
  @override
  final LinkPreviews? linkPreviews = null;

  @override
  final Profiles profiles = Profiles(NoProfile());

  @override
  final Nip05Resolver nip05 = Nip05Resolver();

  @override
  final PeopleSearch? peopleSearch = null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late MockRelay relay;
  late ChatService chat;
  late Conversation notes;
  late Future<void> Function() close;
  late Shares shares;
  late List<String> discarded;

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  // what the taps start waits for the disk and for the timers of the test
  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(done(), isTrue);
  }

  void share(String text, [List<String> names = const []]) =>
      shares.value = GivenFiles(
        [
          for (final name in names)
            GivenFile(
              name,
              () async => LocalFile.of(
                await File('test/fixtures/photo.jpg').readAsBytes(),
              ),
            ),
        ],
        text: text,
        discard: () async => discarded.add(text),
      );

  Future<void> open(WidgetTester tester, Size size) async {
    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    shares = Shares();
    discarded = [];
    relay = MockRelay();
    await tester.runAsync(relay.start);
    (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    await tester.runAsync(() async {
      await chat.start();
      await chat.send({chat.me}, 'a note');
    });
    notes = chat.conversationWith({chat.me});
  }

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(
          session: Session(_Services(), chat.identity)..chat = chat,
          links: NostrLinks(),
          shares: shares,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> end(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(tester, () => closed);
    await tester.runAsync(relay.stop);
  }

  final dialog = find.byType(Dialog);
  Finder inDialog(Finder finder) =>
      find.descendant(of: dialog, matching: finder);

  Future<void> untilAsked(WidgetTester tester) async {
    await until(tester, () => dialog.evaluate().isNotEmpty);
    await tester.pumpAndSettle();
  }

  String typed(WidgetTester tester) => tester
      .widget<TextField>(
        find.descendant(
          of: find.byType(ChatView),
          matching: find.byType(TextField),
        ),
      )
      .controller!
      .text;

  Future<void> pickNotes(WidgetTester tester) async {
    await tester.tap(inDialog(find.byType(ListTile)).last);
    // not until all settles: what shows that files are copied turns
    await until(tester, () => dialog.evaluate().isEmpty);
  }

  for (final (screen, size) in [
    ('phone', const Size(400, 800)),
    ('tablet', const Size(1000, 1200)),
  ]) {
    testWidgets('what was shared before the messages were open waits for a '
        'conversation, then for the user to send it, on a $screen', (
      tester,
    ) async {
      await open(tester, size);
      share('Look', ['one.jpg', 'two.jpg']);
      await show(tester);
      await untilAsked(tester);
      expect(inDialog(find.text('Share with')), findsOneWidget);

      await pickNotes(tester);
      expect(dialog, findsNothing);
      await until(
        tester,
        () => find.byType(AttachmentBar).evaluate().length == 2,
      );
      expect(typed(tester), 'Look');
      expect(shares.value, isNull);
      await until(tester, () => discarded.isNotEmpty);
      expect(notes.messages, hasLength(1));

      // a link for the conversation that is open already
      share('https://example.com/');
      await untilAsked(tester);
      await pickNotes(tester);
      await tester.pumpAndSettle();
      expect(typed(tester), 'Look\nhttps://example.com/');
      expect(chat.draft(notes.id), 'Look\nhttps://example.com/');
      expect(notes.messages, hasLength(1));
      await end(tester);
    });
  }

  testWidgets('what is shared while the user picks replaces what was, and '
      'goes when they give up', (tester) async {
    await open(tester, const Size(400, 800));
    await show(tester);
    expect(dialog, findsNothing);
    share('one');
    await untilAsked(tester);
    share('two');
    await tester.pumpAndSettle();
    expect(dialog, findsOneWidget);
    await pickNotes(tester);
    expect(dialog, findsNothing);
    expect(typed(tester), 'two');

    discarded.clear();
    share('three');
    await untilAsked(tester);
    await tester.tap(inDialog(find.byType(CloseButton)));
    await tester.pumpAndSettle();
    expect(discarded, ['three']);
    expect(shares.value, isNull);
    // the conversation is still there, as it was
    expect(typed(tester), 'two');
    await end(tester);
  });

  testWidgets('what is shared goes to someone new', (tester) async {
    await open(tester, const Size(400, 800));
    share('Hello');
    await show(tester);
    await untilAsked(tester);
    await tester.tap(inDialog(find.text('New conversation')));
    await tester.pumpAndSettle();
    final someone = 'ab' * 32;
    await tester.enterText(find.byType(TextField).last, someone);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(
      tester.widget<ChatView>(find.byType(ChatView)).conversation,
      chat.conversationWith({someone}),
    );
    expect(typed(tester), 'Hello');
    await end(tester);
  });
}
