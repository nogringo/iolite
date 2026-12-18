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

  @override
  final RelayManager relayManager;

  _Services(this.profiles, this.relayManager);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Opens sockets to this machine only. The fetchers also ask the indexers of
/// the internet, and a handshake with one of them can outlive the test.
class _LocalOnly extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory = (uri, _, _) =>
            uri.host == 'localhost' ||
                (InternetAddress.tryParse(uri.host)?.isLoopback ?? false)
            ? Socket.startConnect(uri.host, uri.port)
            : Future.error(SocketException('${uri.host} is not this machine'));
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('the identity rewrites where it receives messages and where '
      'its profile lives', (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relays are on this machine: a widget test refuses every connection
    HttpOverrides.global = _LocalOnly();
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

    final relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    final session =
        Session(_Services(Profiles(NoProfile()), relayManager), chat.identity)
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

    final field = find.byType(TextField);
    String typed() => tester.widget<TextField>(field).controller!.text;

    await tester.tap(edit.at(1));
    await tester.pump();
    // nothing to save before the list changes
    expect(enabled(save), isFalse);
    await tester.enterText(field, 'nope ${other.url} wss//relay.example.com');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.text(other.url), findsOneWidget);
    expect(
      find.text(
        'These are not relay addresses: "nope", "wss//relay.example.com".',
      ),
      findsOneWidget,
    );
    // what is not an address stays in the field, to be corrected
    expect(typed(), 'nope wss//relay.example.com');

    // what is typed and not added yet is saved too, so it is checked
    await tester.enterText(field, 'nope');
    await tester.pump();
    expect(find.textContaining('not relay addresses'), findsNothing);
    await tester.tap(save);
    await tester.pump();
    expect(find.text('"nope" is not a relay address.'), findsOneWidget);

    await tester.enterText(field, '');
    await tester.pump();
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
    // a pasted list, each relay once however it was written
    await tester.enterText(
      field,
      '${relay.url}/\n${other.url}\n${relay.url.toUpperCase()}',
    );
    await tester.pump();
    expect(typed(), isEmpty);
    await tester.tap(save);
    await until(() => save.evaluate().isEmpty);
    await until(() => find.text(relay.url).evaluate().isNotEmpty);
    expect(chat.identityRelays, [relay.url, other.url]);
    expect(find.text(other.url), findsNWidgets(2));

    // a relay that does not answer says so, and is saved only when asked again
    const silent = 'ws://127.0.0.1:1';
    final saveAnyway = find.widgetWithText(FilledButton, 'Save anyway');
    await tester.tap(edit.at(0));
    await tester.pump();
    await tester.enterText(field, silent);
    await tester.pump();
    await tester.tap(save);
    await until(() => saveAnyway.evaluate().isNotEmpty);
    expect(find.text('Does not answer'), findsOneWidget);
    expect(chat.identityRelays, [relay.url, other.url]);

    await tester.tap(saveAnyway);
    await until(() => saveAnyway.evaluate().isEmpty);
    expect(chat.identityRelays, [relay.url, other.url, silent]);

    await tester.tap(edit.at(0));
    await tester.pump();
    await tester.tap(find.byTooltip('Remove $silent'));
    await tester.pump();
    await tester.tap(save);
    await until(() => save.evaluate().isEmpty);
    expect(chat.identityRelays, [relay.url, other.url]);
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relayManager.dispose);
    await tester.runAsync(relay.stop);
    await tester.runAsync(other.stop);
    // a refused connection waits before its next attempt, and gives up then
    await tester.pump(const Duration(seconds: 5));
  });
}
