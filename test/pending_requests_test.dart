import 'dart:async';
import 'dart:io';

import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip05/dostr_nip05.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/link_previews.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/centered_scroll.dart';
import 'package:iolite/src/ui/conversation_dialog.dart';
import 'package:iolite/src/ui/edit_profile_screen.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/moderation.dart';
import 'package:iolite/src/ui/new_chat_dialog.dart';
import 'package:iolite/src/ui/pending_requests.dart';
import 'package:material_ui/material_ui.dart';

import 'asking_signer.dart';
import 'fake_profile_editor.dart';
import 'local_chat.dart';

class _Services implements Services {
  @override
  final LinkPreviews? linkPreviews = null;

  @override
  final profiles = Profiles(NoProfile());

  @override
  final session = ValueNotifier<Session?>(null);

  @override
  Stream<String> get bunkerAuthUrls => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoAddress implements Nip05Resolver {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _app(Services services, Widget home) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  builder: (context, child) =>
      PendingRequests(services: services, child: child!),
  home: home,
);

final _one = find.text('Approve the request in your identity signer');

Future<void> _close(WidgetTester tester, Future<void> Function() close) async {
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
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('only a request that waits for a second is shown', (
    tester,
  ) async {
    final services = _Services();
    final signer = AskingSigner();
    services.session.value = Session(services, signer);
    await tester.pumpWidget(_app(services, const Scaffold()));

    signer.ask();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    expect(_one, findsNothing);
    signer.cancelRequest('1');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(_one, findsNothing);

    signer.ask('2');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    signer.ask('3');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(_one, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 900));
    expect(
      find.text('Approve the 2 requests in your identity signer'),
      findsOneWidget,
    );

    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump();
    expect(signer.pendingRequests, isEmpty);
    expect(find.byType(Card), findsNothing);
  });

  testWidgets('a request leaves the notices of the conversation list to be '
      'read and tapped', (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    await tester.runAsync(() async {
      await chat.start();
      await chat.send({chat.me}, 'a note');
    });
    final services = _Services();
    final signer = AskingSigner();
    final session = services.session.value = Session(services, signer)
      ..chat = chat;
    await tester.pumpWidget(
      _app(services, HomeScreen(session: session, links: NostrLinks())),
    );
    await tester.pump();
    final notice = find.textContaining('Nobody can write to you yet');
    final before = tester.getTopLeft(notice);

    signer.ask();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    final card = find.ancestor(of: _one, matching: find.byType(Card));
    expect(
      tester.getTopLeft(notice).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(card).dy),
    );

    // in two columns the card is over the conversation
    tester.view.physicalSize = const Size(1000, 600);
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
    expect(
      tester.getTopLeft(notice).dy,
      lessThan(tester.getSize(card).height + tester.getTopLeft(card).dy),
    );
    expect(
      tester.getTopLeft(card).dx,
      greaterThan(tester.getTopRight(find.byType(CustomScrollView)).dx),
    );

    tester.view.physicalSize = const Size(800, 600);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    expect(tester.getTopLeft(notice), before);

    await _close(tester, close);
    await tester.runAsync(relay.stop);
  });

  testWidgets('a request covers nothing of the other screens of a phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final services = _Services();
    final signer = AskingSigner();
    services.session.value = Session(services, signer);
    final Services(:profiles) = services;
    await tester.pumpWidget(_app(services, const Scaffold()));
    signer.ask();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    final bottom = tester
        .getBottomLeft(find.ancestor(of: _one, matching: find.byType(Card)))
        .dy;

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    Future<void> shows(void Function() open, Type top) async {
      open();
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byType(top)).dy,
        greaterThanOrEqualTo(bottom),
      );
      navigator.pop();
      await tester.pumpAndSettle();
    }

    void push(Widget screen) =>
        navigator.push(MaterialPageRoute<void>(builder: (_) => screen));

    await shows(
      () => push(EditProfileScreen(editor: FakeProfileEditor())),
      CenteredScroll,
    );
    await shows(
      () => push(BlockedScreen(chat: chat, profiles: profiles)),
      CenteredScroll,
    );
    await shows(
      () => push(
        ConversationDialog(chat: chat, profiles: profiles, title: 'Forward'),
      ),
      TextField,
    );
    await shows(
      () => showNewChatDialog(
        navigator.context,
        chat: chat,
        profiles: profiles,
        nip05: _NoAddress(),
        search: null,
      ),
      TextField,
    );

    await _close(tester, close);
    await tester.runAsync(relay.stop);
  });
}
