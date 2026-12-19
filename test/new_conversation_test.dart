import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip05/dostr_nip05.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

import 'local_chat.dart';

class _Services implements Services {
  @override
  final Profiles profiles = Profiles(NoProfile());

  @override
  final Nip05Resolver nip05;

  _Services(this.nip05);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final bob = 'b0' * 32;
  final carol = 'ca' * 32;

  late MockRelay relay;
  late ChatService chat;
  late Future<void> Function() close;
  late Future<http.Response> Function(Uri url) answer;
  late List<Uri> asked;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    asked = [];
    answer = (_) async => http.Response(
      jsonEncode({
        'names': {'bob': bob},
      }),
      200,
    );
  });

  Future<void> openDialog(WidgetTester tester) async {
    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    relay = MockRelay();
    await tester.runAsync(relay.start);
    (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final nip05 = Nip05Resolver(
      httpClient: MockClient((request) {
        asked.add(request.url);
        return answer(request.url);
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(
          session: Session(_Services(nip05), chat.identity)..chat = chat,
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('New conversation'));
    await tester.pumpAndSettle();
  }

  Future<void> start(WidgetTester tester, String typed) async {
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      typed,
    );
    await tester.tap(find.text('Start'));
    await tester.pump();
  }

  /// Who the open conversation is with, besides the user.
  Set<String>? openedWith(WidgetTester tester) {
    final view = find.byType(ChatView);
    if (view.evaluate().isEmpty) return null;
    return tester
        .widget<ChatView>(view)
        .conversation
        .othersThan(chat.me)
        .toSet();
  }

  Future<void> finish(WidgetTester tester) async {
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
  }

  testWidgets('a name@domain address opens the conversation with its key', (
    tester,
  ) async {
    await openDialog(tester);
    await start(tester, 'Bob@example.com');
    await tester.pump(const Duration(seconds: 1));

    expect(asked, [
      Uri.parse('https://example.com/.well-known/nostr.json?name=bob'),
    ]);
    expect(find.byType(AlertDialog), findsNothing);
    expect(openedWith(tester), {bob});
    await finish(tester);
  });

  testWidgets('an npub and an address start a group', (tester) async {
    await openDialog(tester);
    await start(tester, '${Npub(carol).encode()}\nbob@example.com');
    await tester.pump(const Duration(seconds: 1));

    expect(openedWith(tester), {bob, carol});
    await finish(tester);
  });

  testWidgets('says which address does not exist, and asks nobody about a '
      'text that is not one', (tester) async {
    await openDialog(tester);
    await start(tester, 'bob@example.com nobody');
    expect(find.textContaining('"nobody" is not an npub'), findsOneWidget);
    expect(asked, isEmpty);

    await start(tester, 'bob@example.com, zed@example.com');
    await tester.pump(const Duration(seconds: 1));
    expect(
      find.text('"zed@example.com" does not exist. Check its spelling.'),
      findsOneWidget,
    );
    expect(openedWith(tester), isNull);
    await finish(tester);
  });

  testWidgets('a domain that did not answer is asked again on a retry', (
    tester,
  ) async {
    final works = answer;
    answer = (_) async => throw http.ClientException('unreachable');
    await openDialog(tester);
    await start(tester, 'bob@example.com');
    await tester.pump(const Duration(seconds: 1));
    expect(
      find.textContaining('"bob@example.com" could not be looked up.'),
      findsOneWidget,
    );

    answer = works;
    await tester.tap(find.text('Start'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(openedWith(tester), {bob});
    await finish(tester);
  });

  testWidgets('an answer that comes while the cancelled dialog fades out '
      'opens nothing and closes nothing', (tester) async {
    final late = Completer<http.Response>();
    final works = answer;
    answer = (_) => late.future;
    await openDialog(tester);
    await start(tester, 'bob@example.com');
    expect(find.bySemanticsLabel('Working'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Start'))
          .onPressed,
      isNull,
    );

    await tester.tap(find.text('Cancel'));
    await tester.pump();
    late.complete(await works(Uri()));
    await tester.pump();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(openedWith(tester), isNull);
    await finish(tester);
  });
}
