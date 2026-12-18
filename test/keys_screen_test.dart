import 'dart:async';
import 'dart:io';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/relay_list_editor.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/keys_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

import 'local_chat.dart';

class _Services implements Services {
  @override
  final Profiles profiles;

  _Services(this.profiles);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('the identity rewrites where it receives messages and where '
      'its profile lives', (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relays are on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    final other = MockRelay();
    await tester.runAsync(relay.start);
    await tester.runAsync(other.start);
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

    List<Nip01Event> held(MockRelay relay, int kind) =>
        relay.matchingEvents(Filter(authors: [chat.me], kinds: [kind]));

    final session = Session(_Services(Profiles(NoProfile())), chat.identity)
      ..chat = chat
      ..dataSigners = chat.dataSigners
      ..relayList = RelayListEditor(
        identity: chat.identity,
        fetcher: Nip65Fetcher(
          reqs: chat.reqs,
          relays: [relay.url],
          // of the test clock, which runs far ahead of the relay
          timeout: const Duration(minutes: 1),
          maxAge: Duration.zero,
        ),
        queue: chat.queue,
        indexers: [relay.url],
      );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: KeysScreen(session: session),
      ),
    );
    final edit = find.widgetWithText(TextButton, 'Edit');
    final save = find.widgetWithText(FilledButton, 'Save relays');
    bool enabled(Finder button) =>
        tester.widget<ButtonStyleButton>(button).onPressed != null;

    // the relay list is not rewritten before the relays gave it
    expect(find.text('Profile relays'), findsOneWidget);
    await until(() => enabled(edit.at(1)));
    expect(find.text(other.url), findsNothing);

    await tester.tap(edit.at(1));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'not a relay');
    await tester.tap(save);
    await tester.pump();
    expect(find.text('"not a relay" is not a relay address.'), findsOneWidget);

    await tester.enterText(find.byType(TextField), other.url);
    await tester.tap(save);
    await until(() => save.evaluate().isEmpty);
    expect(find.text(other.url), findsOneWidget);
    await until(() => held(other, 10002).isNotEmpty);
    expect(held(relay, 10002).single.tags, [
      ['r', other.url],
    ]);

    expect(find.text('Message relays'), findsOneWidget);
    await tester.tap(edit.at(0));
    await tester.pump();
    await tester.enterText(
      find.byType(TextField),
      '${relay.url}\n${other.url}',
    );
    await tester.tap(save);
    await until(() => save.evaluate().isEmpty);
    await until(() => find.text(relay.url).evaluate().isNotEmpty);
    expect(chat.identityRelays, [relay.url, other.url]);
    expect(find.text(other.url), findsNWidgets(2));
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
    await tester.runAsync(other.stop);
  });
}
