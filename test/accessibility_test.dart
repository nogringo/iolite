import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip05/dostr_nip05.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/link_previews.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/people_search.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

import 'local_chat.dart';
import 'local_only.dart';

class _Names implements MetadataFetcher {
  final Map<String, String> names;

  _Names(this.names);

  @override
  Future<Nip01Event?> fetch(String pubkey, {bool forceRefresh = false}) async =>
      Nip01Event(
        pubkey: pubkey,
        kind: 0,
        tags: const [],
        content: jsonEncode({'name': names[pubkey]}),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Services implements Services {
  @override
  final LinkPreviews? linkPreviews = null;
  @override
  final nip05 = Nip05Resolver();
  @override
  final PeopleSearch? peopleSearch = null;
  @override
  final Profiles profiles;
  @override
  final List<String> identities;

  _Services(this.profiles, this.identities);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Alice, who wrote to Bob and to Carol, in front of the home screen.
Future<void> _withHome(
  WidgetTester tester,
  Future<void> Function() body, {
  Size size = const Size(1200, 700),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  // the relay is on this machine: a widget test refuses every connection
  HttpOverrides.global = LocalOnly();
  final relay = MockRelay();
  await tester.runAsync(relay.start);
  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(done(), isTrue);
  }

  final people = <ChatService>[];
  final closes = <Future<void> Function()>[];
  await tester.runAsync(() async {
    for (var i = 0; i < 3; i++) {
      final (chat, close) = await openChat(relay);
      people.add(chat);
      closes.add(close);
      await chat.start();
      await chat.publishDmRelays([relay.url]);
    }
    final [alice, bob, carol] = people;
    await alice.send({bob.me}, 'hello Bob');
    for (var i = 0; i < 6; i++) {
      await alice.send({carol.me}, 'message $i');
    }
  });
  final [alice, bob, carol] = people;
  final profiles = Profiles(
    _Names({alice.me: 'Alice', bob.me: 'Bob', carol.me: 'Carol'}),
  );
  final session = Session(
    _Services(profiles, [alice.me, bob.me]),
    alice.identity,
  )..chat = alice;
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: HomeScreen(session: session, links: NostrLinks()),
    ),
  );
  await tester.pumpAndSettle();

  await body();

  await tester.pumpWidget(const SizedBox());
  for (final close in closes) {
    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
  }
  await tester.runAsync(relay.stop);
}

/// What a screen reader says of the text field in use.
SemanticsNode _fieldInUse(WidgetTester tester) => tester.getSemantics(
  find.byWidgetPredicate(
    (widget) => widget is EditableText && widget.focusNode.hasFocus,
  ),
);

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('in two columns, the keyboard and a screen reader leave the list '
      'before they enter the conversation', (tester) async {
    await _withHome(tester, () async {
      await tester.tap(find.widgetWithText(ListTile, 'Carol'));
      await tester.pumpAndSettle();
      final list = tester.getRect(
        find
            .ancestor(
              of: find.byTooltip('Account'),
              matching: find.byType(Scaffold),
            )
            .first,
      );

      final inList = <bool>[];
      final field = find.widgetWithText(TextField, 'Message');
      final focus = tester.widget<TextField>(field).focusNode!;
      for (var i = 0; i < 40 && !focus.hasFocus; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        inList.add(
          list.contains(FocusManager.instance.primaryFocus!.rect.center),
        );
      }
      expect(focus.hasFocus, isTrue);
      expect(inList.first, isTrue);
      expect(inList.skipWhile((inList) => inList), everyElement(isFalse));

      final said = [
        for (final node in tester.semantics.simulatedAccessibilityTraversal())
          '${node.label}${node.tooltip}',
      ];
      final bob = said.indexWhere((said) => said.contains('hello Bob'));
      final actions = said.indexOf('Conversation actions');
      expect(bob, isNonNegative);
      expect(actions, greaterThan(bob));
      expect(
        said.indexWhere((said) => said.startsWith('You, message 0')),
        greaterThan(actions),
      );
    });
  });

  testWidgets('a field keeps its name once something is typed', (tester) async {
    await _withHome(tester, () async {
      Future<void> expectName(Finder field, String name) async {
        await tester.tap(field);
        for (final typed in ['', 'message', '']) {
          await tester.enterText(field, typed);
          await tester.pumpAndSettle();
          final node = _fieldInUse(tester);
          expect(node.label, name, reason: 'with "$typed" in it');
          expect(node.value, typed);
          expect(node.flagsCollection.isTextField, isTrue);
        }
      }

      await expectName(find.widgetWithIcon(TextField, Icons.search), 'Search');

      await tester.tap(find.widgetWithText(ListTile, 'Carol'));
      await tester.pumpAndSettle();
      await expectName(find.byType(TextField).last, 'Message');

      await tester.tap(find.byTooltip('Message actions').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Forward'));
      await tester.pumpAndSettle();
      await expectName(find.byType(TextField).last, 'Search');
    });
  });

  testWidgets('the menu of the accounts says which one is in use', (
    tester,
  ) async {
    await _withHome(tester, () async {
      await tester.tap(find.byTooltip('Account'));
      await tester.pumpAndSettle();
      Matcher isAccount(String name, {required bool isSelected}) =>
          isSemantics(label: name, isButton: true, isSelected: isSelected);
      expect(
        tester.getSemantics(find.text('Alice')),
        isAccount('Alice', isSelected: true),
      );
      expect(
        tester.getSemantics(find.text('Bob').last),
        isAccount('Bob', isSelected: false),
      );
    });
  });

  testWidgets('a search that finds nothing says so', (tester) async {
    await _withHome(tester, () async {
      Future<void> expectSaid(
        Finder field, [
        String said = 'Nothing found for "zzzz".',
      ]) async {
        await tester.enterText(field, 'zzzz');
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(find.text(said).last),
          isSemantics(label: said, isLiveRegion: true),
        );
      }

      await expectSaid(find.byType(TextField));

      await tester.tap(find.byTooltip('New conversation'));
      await tester.pumpAndSettle();
      await expectSaid(
        find.byType(TextField).last,
        'Nobody found for "zzzz". Ask this person for their address, or scan '
        'their QR code.',
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Clear the search'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Carol'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Message actions').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Forward'));
      await tester.pumpAndSettle();
      await expectSaid(find.byType(TextField).last);
    });
  });
}
