import 'dart:async';
import 'dart:io';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/data_relays_screen.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/keys_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

import 'local_chat.dart';
import 'local_only.dart';

class _Services implements Services {
  @override
  final Profiles profiles = Profiles(NoProfile());

  @override
  final RelayManager relayManager = RelayManager(
    nostrTransportFactory: webSocketTransportFactory(),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends Session {
  final List<List<RelayUrl>> saved = [];

  _Session(super.services, super.account);

  @override
  Future<void> setDataRelays(List<RelayUrl> relays) async => saved.add(relays);
}

void main() {
  late MockRelay relay, other;
  late ChatService chat;
  late Future<void> Function() closeChat;
  late _Session session;

  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(seconds: 1));
    }
    expect(done(), isTrue);
  }

  Future<void> show(WidgetTester tester, Widget Function() screen) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // the relays are on this machine: a widget test refuses every connection
    HttpOverrides.global = LocalOnly();
    FlutterSecureStorage.setMockInitialValues({});
    relay = MockRelay();
    other = MockRelay();
    await tester.runAsync(relay.start);
    await tester.runAsync(other.start);
    (chat, closeChat) = (await tester.runAsync(() => openChat(relay)))!;
    session = _Session(_Services(), chat.identity)
      ..chat = chat
      ..dataSigners = chat.dataSigners;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: screen(),
      ),
    );
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(closeChat().whenComplete(() => closed = true));
    await until(tester, () => closed);
    await tester.runAsync(session.services.relayManager.dispose);
    await tester.runAsync(relay.stop);
    await tester.runAsync(other.stop);
    await tester.pump(const Duration(seconds: 5));
  }

  testWidgets('without private relays the user is asked for them, and none '
      'is proposed', (tester) async {
    await show(tester, () => DataRelaysScreen(session: session));
    expect(find.text('Choose your data relays'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Choose relays'));
    await tester.pump();
    expect(find.byTooltip(RegExp('^Remove ')), findsNothing);
    await tester.enterText(find.byType(TextField), relay.url);
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save relays'));
    await until(tester, () => session.saved.isNotEmpty);
    expect(session.saved, [
      [relay.url],
    ]);
    await close(tester);
  });

  testWidgets('a relay that refuses the data key shows on both screens, '
      'until it takes it', (tester) async {
    await show(tester, () => HomeScreen(session: session));
    final notice = find.text('One of your data relays refuses your data key.');
    expect(notice, findsNothing);

    other.rejectEventsWith = 'restricted: not a member';
    await tester.runAsync(() async {
      await chat.start();
      chat.setDraft('any', 'a draft');
    });
    chat.setDataRelays([relay.url, other.url]);
    await until(tester, () => notice.evaluate().isNotEmpty);

    await tester.tap(find.text('See relays'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(KeysScreen), findsOneWidget);
    final refusal = find.text(
      'Refuses your data key: restricted: not a member',
    );
    expect(refusal, findsOneWidget);

    other.rejectEventsWith = null;
    await tester.tap(find.widgetWithText(TextButton, 'Try again'));
    await until(
      tester,
      () => refusal.evaluate().isEmpty && other.events.isNotEmpty,
    );
    expect(chat.dataRelayRefusals, isEmpty);
    expect(tester.takeException(), isNull);
    await close(tester);
  });
}
