import 'dart:async';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:dostr_nip55/dostr_nip55.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/file_servers.dart';
import 'package:iolite/src/config.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';
import 'package:iolite/src/data_keys/data_signers.dart';
import 'package:iolite/src/message_relay_checks.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/relay_list_editor.dart';
import 'package:iolite/src/server_list_editor.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/keys_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/relay_tile.dart';
import 'package:material_ui/material_ui.dart';

import 'local_chat.dart';
import 'local_only.dart';

class _Services implements Services {
  @override
  final Profiles profiles;

  @override
  final RelayManager relayManager;

  @override
  final FakeRelayInfo relayInfo = FakeRelayInfo();

  _Services(this.profiles, this.relayManager);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends Session {
  _Session(super.services, super.account);

  @override
  MessageRelayChecks get messageRelayChecks => NoDoubts(services.relayManager);
}

class _NoDataSigners implements DataSigners {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Fails to read the list as long as [silent].
class _SilentRelays implements ServerListEditor {
  var silent = true;

  @override
  Future<Nip01Event?> read() async => silent
      ? throw const ServerListNotReadException('wss://relay.test: timeout')
      : null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OneServer implements ServerListEditor {
  @override
  Future<Nip01Event?> read() async => Nip01Event(
    pubkey: '0' * 64,
    kind: 10063,
    tags: const [
      ['server', 'https://files.example.com'],
    ],
    content: '',
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _KeySession extends Session {
  @override
  final DataKeyList list;

  _KeySession(super.services, super.account, DataKey key)
    : list = DataKeyList(keys: [key]);
}

class _OneDataSigner implements DataSigners {
  final NostrSigner signer;

  const _OneDataSigner(this.signer);

  @override
  NostrSigner? signerOf(String pubkey) =>
      pubkey == signer.publicKey ? signer : null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Folds or unfolds the list called [title].
Future<void> _tapList(WidgetTester tester, String title) async {
  await tester.tap(find.widgetWithText(ListTile, title));
  await tester.pump();
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('the identity rewrites where it receives messages and where '
      'its profile lives', (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relays are on this machine: a widget test refuses every connection
    HttpOverrides.global = LocalOnly();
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
        _Session(_Services(Profiles(NoProfile()), relayManager), chat.identity)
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

    // each list says how it fares, and shows the rest once asked
    expect(edit, findsNothing);
    await until(() => find.text('None chosen').evaluate().length == 2);
    await until(() => find.text('1 relay, online').evaluate().isNotEmpty);
    await _tapList(tester, 'Receiving messages');
    await _tapList(tester, 'Public profile');

    // the test font is wide: at this scale the label is short, as in Roboto
    tester.platformDispatcher.textScaleFactorTestValue = 0.4;
    await tester.pump();
    for (final button in edit.evaluate()) {
      final hovered = tester.getRect(
        find.descendant(
          of: find.byWidget(button.widget),
          matching: find.byType(Material),
        ),
      );
      final label = tester.getRect(
        find.descendant(
          of: find.byWidget(button.widget),
          matching: find.text('Edit'),
        ),
      );
      expect(hovered.center.dx, moreOrLessEquals(label.center.dx));
    }
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await tester.pump();

    // the relay list is not rewritten before the relays gave it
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
    await letSocketsClose(tester);
  });

  testWidgets('a profile relay that refuses the profile says so, and is asked '
      'again or replaced', (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    HttpOverrides.global = LocalOnly();
    final relay = MockRelay();
    final other = MockRelay(rejectEventsWith: 'blocked: not on the list');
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

    Future<Nip01Event> signed(int kind, List<List<String>> tags) =>
        chat.identity.sign(
          Nip01Event(pubkey: chat.me, kind: kind, tags: tags, content: '{}'),
        );
    await tester.runAsync(() async {
      relay.publish(
        await signed(10002, [
          ['r', relay.url],
          ['r', other.url],
        ]),
      );
      await chat.queue.publish(
        await signed(0, const []),
        relaySet: UrlSet.explicit([relay.url, other.url]),
        account: chat.me,
      );
    });

    final relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    final session =
        _Session(_Services(Profiles(NoProfile()), relayManager), chat.identity)
          ..chat = chat
          ..dataSigners = chat.dataSigners
          ..relayList = RelayListEditor(
            identity: chat.identity,
            fetcher: Nip65Fetcher(
              reqs: chat.reqs,
              relays: [relay.url],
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
    final refusal = find.text(
      'Refuses your profile or your lists: not on the list',
    );
    // the folded list says it already
    final problem = find.text('Problem with ${other.url}');
    await until(() => problem.evaluate().isNotEmpty);
    expect(refusal, findsNothing);
    await _tapList(tester, 'Public profile');
    // the other relay took it
    expect(refusal, findsOneWidget);
    final checking = find.byType(LinearProgressIndicator);
    await until(() => checking.evaluate().isEmpty);

    await tester.tap(find.widgetWithText(TextButton, 'Replace'));
    await tester.pump();
    expect(find.byTooltip('Remove ${relay.url}'), findsOneWidget);
    expect(find.byTooltip('Remove ${other.url}'), findsNothing);
    for (final offered in fallbackRelays) {
      expect(find.byTooltip('Add ${shownRelay(offered)}'), findsOneWidget);
    }
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    other.rejectEventsWith = null;
    await tester.tap(find.widgetWithText(TextButton, 'Try again'));
    await until(() => refusal.evaluate().isEmpty && other.events.isNotEmpty);
    expect(other.events.single.kind, 0);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relayManager.dispose);
    await tester.runAsync(relay.stop);
    await tester.runAsync(other.stop);
    await letSocketsClose(tester);
  });

  testWidgets('a profile relay or a data relay that does not answer says so, '
      'until it does', (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    HttpOverrides.global = LocalOnly();
    final relay = MockRelay();
    final other = MockRelay();
    await tester.runAsync(relay.start);
    await tester.runAsync(other.start);
    final otherUrl = other.url;
    final port = Uri.parse(otherUrl).port;
    await tester.runAsync(other.stop);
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
      relay.publish(
        await chat.identity.sign(
          Nip01Event(
            pubkey: chat.me,
            kind: 10002,
            tags: [
              ['r', relay.url],
              ['r', otherUrl],
            ],
            content: '',
          ),
        ),
      );
    });
    chat.setDataRelays([relay.url, otherUrl]);

    final relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    final session =
        _Session(_Services(Profiles(NoProfile()), relayManager), chat.identity)
          ..chat = chat
          ..dataSigners = chat.dataSigners
          ..relayList = RelayListEditor(
            identity: chat.identity,
            fetcher: Nip65Fetcher(
              reqs: chat.reqs,
              relays: [relay.url],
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
    final problem = find.text('Problem with $otherUrl');
    await until(() => problem.evaluate().length == 2);
    // nothing moves under the user once the screen is open
    final silent = find.text('Does not answer');
    expect(silent, findsNothing);

    await _tapList(tester, 'Public profile');
    await _tapList(tester, 'Data relays');
    expect(silent, findsNWidgets(2));
    // it lets nobody in: an npub would not help
    expect(find.textContaining('for its members'), findsNothing);
    expect(find.text('Copy npub'), findsNothing);

    final back = MockRelay(port: port);
    await tester.runAsync(back.start);
    final tryAgain = find.widgetWithText(TextButton, 'Try again');
    await tester.tap(tryAgain.first);
    await until(() => silent.evaluate().length == 1);
    await tester.tap(tryAgain);
    await until(() => silent.evaluate().isEmpty);
    expect(problem, findsNothing);
    expect(find.text('2 relays, all online'), findsNWidgets(2));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relayManager.dispose);
    await tester.runAsync(relay.stop);
    await tester.runAsync(back.stop);
    await letSocketsClose(tester);
  });

  testWidgets('the identity takes off a server where it receives '
      'files, takes the one offered, and adds another', (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    HttpOverrides.global = LocalOnly();
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    const server = 'https://files.example.com';
    final list = (await tester.runAsync(
      () => chat.identity.sign(
        Nip01Event(
          pubkey: chat.me,
          kind: kInboxServersKind,
          tags: [
            ['server', server],
            ['client', 'another app'],
          ],
          content: '',
        ),
      ),
    ))!;
    relay.publish(list);
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    final relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    final session =
        _Session(_Services(Profiles(NoProfile()), relayManager), chat.identity)
          ..chat = chat
          ..dataSigners = chat.dataSigners
          ..inboxServers = ServerListEditor(
            identity: chat.identity,
            fetcher: OutboxFetcher(
              reqs: chat.reqs,
              kind: kInboxServersKind,
              relays: [relay.url],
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
    // folded, the list shows its addresses
    await until(() => find.text(shownServer(server)).evaluate().isNotEmpty);
    await _tapList(tester, 'Receiving files');
    expect(find.text(shownServer(server)), findsNWidgets(2));

    final edit = find.widgetWithText(TextButton, 'Edit');
    final save = find.widgetWithText(FilledButton, 'Save servers');
    expect(find.byTooltip('Remove ${shownServer(server)}'), findsNothing);
    await tester.tap(edit);
    await tester.pump();
    await tester.tap(find.byTooltip('Remove ${shownServer(server)}'));
    await tester.pump();
    await tester.tap(save);
    await until(() => save.evaluate().isEmpty);
    expect(find.textContaining('go by link'), findsOneWidget);
    // as the message relays
    expect(find.text('None chosen'), findsNWidgets(2));
    List<Nip01Event> held() => relay.matchingEvents(
      Filter(authors: [chat.me], kinds: [kInboxServersKind]),
    );
    await until(() => held().single.id != list.id);
    expect(held().single.tags, [
      ['client', 'another app'],
    ]);

    final offered = Uri.parse(defaultInboxServer).host;
    await tester.tap(find.text('Receive files on $offered'));
    await until(() => find.text(offered).evaluate().isNotEmpty);
    await until(() => held().single.tags.length == 2);
    expect(held().single.tags, [
      ['server', defaultInboxServer],
      ['client', 'another app'],
    ]);
    expect(find.text('Receive files on $offered'), findsNothing);

    await tester.tap(edit);
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'other.example.com/files');
    await tester.pump();
    await tester.tap(save);
    await until(() => save.evaluate().isEmpty);
    await until(() => held().single.tags.length == 3);
    expect(held().single.tags, [
      ['server', defaultInboxServer],
      ['server', 'https://other.example.com'],
      ['client', 'another app'],
    ]);
    expect(find.text('other.example.com'), findsOneWidget);
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relayManager.dispose);
    await tester.runAsync(relay.stop);
    await letSocketsClose(tester);
  });

  testWidgets('the messages to send later have their schedulers here', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    HttpOverrides.global = LocalOnly();
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    final session =
        _Session(_Services(Profiles(NoProfile()), relayManager), chat.identity)
          ..chat = chat
          ..dataSigners = chat.dataSigners;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: KeysScreen(session: session),
      ),
    );
    final name = find.text(chat.schedulerNameOf(chat.defaultScheduler));
    expect(name, findsOneWidget);
    await _tapList(tester, 'Schedulers');
    expect(name, findsNWidgets(2));
    expect(find.textContaining('not who writes it'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Edit'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Host your own'), findsOneWidget);
    expect(find.textContaining('Proposed by iolite'), findsOneWidget);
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
    await tester.runAsync(relayManager.dispose);
    await tester.runAsync(relay.stop);
    await letSocketsClose(tester);
  });

  testWidgets('the identity chooses where it puts its files', (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    HttpOverrides.global = LocalOnly();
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

    final relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    final session =
        _Session(_Services(Profiles(NoProfile()), relayManager), chat.identity)
          ..chat = chat
          ..dataSigners = chat.dataSigners
          ..blossomServers = ServerListEditor(
            identity: chat.identity,
            fetcher: BlossomServersFetcher(
              reqs: chat.reqs,
              relays: [relay.url],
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
    final none = find.text(
      'You have not chosen any. '
      'iolite uses these: blossom.yakihonne.com, nostr.download.',
    );
    await until(
      () => find
          .text('blossom.yakihonne.com, nostr.download')
          .evaluate()
          .isNotEmpty,
    );
    await _tapList(tester, 'Sending files');
    expect(none, findsOneWidget);

    final edit = find.widgetWithText(TextButton, 'Edit');
    final save = find.widgetWithText(FilledButton, 'Save servers');
    final field = find.byType(TextField);
    List<List<String>>? saved() => relay
        .matchingEvents(Filter(authors: [chat.me], kinds: [10063]))
        .singleOrNull
        ?.tags;
    bool canSave() => tester.widget<FilledButton>(save).onPressed != null;

    await tester.tap(edit);
    await tester.pump();
    expect(canSave(), isFalse);
    // a pasted list, each server once however it was written
    await tester.enterText(
      field,
      'files.example.com/\nhttps://FILES.example.com nope',
    );
    await tester.pump();
    expect(find.text('files.example.com'), findsOneWidget);
    expect(find.text('"nope" is not a server address.'), findsOneWidget);
    await tester.tap(save);
    await tester.pump();
    expect(saved(), isNull);

    await tester.enterText(field, '');
    await tester.pump();
    final [kept, _] = defaultBlossomServers;
    await tester.tap(find.byTooltip('Add ${shownServer(kept)}'));
    await tester.pump();
    expect(find.byTooltip('Add ${shownServer(kept)}'), findsNothing);
    await tester.tap(save);
    await until(() => save.evaluate().isEmpty && saved() != null);
    expect(saved(), [
      ['server', 'https://files.example.com'],
      ['server', kept],
    ]);
    expect(none, findsNothing);
    expect(find.text('files.example.com'), findsOneWidget);

    // more servers are offered to who asks for them
    await tester.tap(edit);
    await tester.pump();
    final [picked, ...others] = otherBlossomServers;
    expect(find.byTooltip('Add ${shownServer(picked)}'), findsNothing);
    await tester.tap(find.text('Other servers that take your files'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add ${shownServer(picked)}'));
    await tester.pump();
    expect(find.byTooltip('Add ${shownServer(picked)}'), findsNothing);
    for (final other in others) {
      expect(find.byTooltip('Add ${shownServer(other)}'), findsOneWidget);
    }
    await tester.tap(save);
    await until(() => save.evaluate().isEmpty && saved()!.length == 3);
    expect(saved()!.last, ['server', picked]);

    // without a server, the default ones are used again
    await tester.tap(edit);
    await tester.pump();
    for (final server in ['https://files.example.com', kept, picked]) {
      await tester.tap(find.byTooltip('Remove ${shownServer(server)}'));
      await tester.pump();
    }
    await tester.pump();
    await tester.tap(save);
    await until(() => save.evaluate().isEmpty && saved()!.isEmpty);
    expect(none, findsOneWidget);
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relayManager.dispose);
    await tester.runAsync(relay.stop);
    await letSocketsClose(tester);
  });

  testWidgets('a list of file servers that was not read is not edited', (
    tester,
  ) async {
    final relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    addTearDown(relayManager.dispose);
    final editor = _SilentRelays();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: KeysScreen(
          session:
              Session(
                  _Services(Profiles(NoProfile()), relayManager),
                  const Bip340SignerFactory().createWithNewKeyPair(),
                )
                ..dataSigners = _NoDataSigners()
                ..blossomServers = editor,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Could not be read'), findsOneWidget);
    await _tapList(tester, 'Sending files');
    final edit = find.widgetWithText(TextButton, 'Edit');
    bool canEdit() => tester.widget<TextButton>(edit).onPressed != null;
    expect(find.textContaining('iolite will not rewrite it'), findsOneWidget);
    expect(find.textContaining('You have not chosen any'), findsNothing);
    expect(canEdit(), isFalse);

    editor.silent = false;
    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(find.textContaining('You have not chosen any'), findsOneWidget);
    expect(canEdit(), isTrue);
  });

  testWidgets('two relays that do not answer are named, more are counted', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    HttpOverrides.global = LocalOnly();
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

    final [one, two, three] = [
      for (final port in [1, 2, 3]) RelayUrl.parse('ws://127.0.0.1:$port'),
    ];
    chat.setDataRelays([one, relay.url, two]);
    final relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    final session =
        _Session(_Services(Profiles(NoProfile()), relayManager), chat.identity)
          ..chat = chat
          ..dataSigners = chat.dataSigners;
    Future<void> show() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: KeysScreen(session: session),
        ),
      );
    }

    await show();
    await until(
      () => find.text('Problem with $one, $two').evaluate().isNotEmpty,
    );

    chat.setDataRelays([one, relay.url, two, three]);
    await show();
    await until(
      () => find.text('3 relays have a problem').evaluate().isNotEmpty,
    );
    expect(find.textContaining(one), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relayManager.dispose);
    await tester.runAsync(relay.stop);
    await letSocketsClose(tester);
  });

  testWidgets('a data key goes by its state, and its npub is not taken for the '
      'address of the user', (tester) async {
    final copied = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text']);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    addTearDown(relayManager.dispose);
    final dataKey = const Bip340SignerFactory().createWithNewKeyPair();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: KeysScreen(
          session: _KeySession(
            _Services(Profiles(NoProfile()), relayManager),
            const Bip340SignerFactory().createWithNewKeyPair(),
            DataKey(pubkey: dataKey.publicKey, scope: kDmScope),
          )..dataSigners = _OneDataSigner(dataKey),
        ),
      ),
    );
    await tester.pump();

    double sizeOf(Finder text) =>
        tester.renderObject<RenderParagraph>(text).text.style!.fontSize!;
    final state = find.text('Active');
    final npub = find.text(shortNpub(dataKey.publicKey));
    expect(find.text('Held on this device'), findsOneWidget);
    expect(
      tester.getTopLeft(npub).dy,
      greaterThan(tester.getRect(state).bottom),
    );
    expect(sizeOf(npub), lessThan(sizeOf(state)));

    final copy = find.byTooltip(
      'Copy the npub of this key. It is not your address.',
    );
    await tester.ensureVisible(copy);
    await tester.tap(copy);
    await tester.pump();
    expect(copied, [Npub(dataKey.publicKey).encode()]);
    expect(npub, findsOneWidget);
  });

  testWidgets('the names of the lists line up with those of their relays', (
    tester,
  ) async {
    final relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    addTearDown(relayManager.dispose);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: KeysScreen(
          session:
              Session(
                  _Services(Profiles(NoProfile()), relayManager),
                  const Bip340SignerFactory().createWithNewKeyPair(),
                )
                ..dataSigners = _NoDataSigners()
                ..blossomServers = _OneServer(),
        ),
      ),
    );
    await tester.pump();
    await _tapList(tester, 'Sending files');
    // folded in the summary, then in the list
    final server = find.text('files.example.com');
    expect(server, findsNWidgets(2));
    final starts = {
      for (final text in [
        find.text('Sending files'),
        server.first,
        server.last,
      ])
        tester.getTopLeft(text).dx,
    };
    expect(starts, hasLength(1));
  }, variant: TargetPlatformVariant.all());

  group('the nsec of the identity', () {
    final copyNsec = find.text('Copy nsec');
    final saferElsewhere = find.textContaining('into a signer app or a bunker');
    final move = find.text('Move to a signer app');

    Future<void> open(WidgetTester tester, NostrSigner account) async {
      final relayManager = RelayManager(
        nostrTransportFactory: webSocketTransportFactory(),
      );
      addTearDown(relayManager.dispose);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: KeysScreen(
            session: Session(
              _Services(Profiles(NoProfile()), relayManager),
              account,
            )..dataSigners = _NoDataSigners(),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('is copied when iolite holds the key', (tester) async {
      final copied = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text']);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final account =
          const Bip340SignerFactory().createWithNewKeyPair() as Bip340Signer;
      await open(tester, account);
      // the key is never one tap away from the clipboard
      expect(copyNsec, findsNothing);
      // without a name, the npub is the title and nothing more
      expect(find.text(shortNpub(account.publicKey)), findsOneWidget);

      await tester.tap(move);
      await tester.pump();
      expect(saferElsewhere, findsOneWidget);
      expect(copied, isEmpty);
      await tester.tap(copyNsec);
      await tester.pump();
      expect(copied, [Nsec(account.privateKey!).encode()]);
      expect(find.text('Copied'), findsOneWidget);
    });

    testWidgets('is not offered when a signer app holds the key', (
      tester,
    ) async {
      await open(
        tester,
        Nip55Signer(
          publicKey: const Bip340SignerFactory()
              .createWithNewKeyPair()
              .publicKey,
          signerApp: const Nip55SignerApp(package: 'com.example.signer'),
        ),
      );

      expect(find.text('Identity'), findsOneWidget);
      expect(move, findsNothing);
    });
  });
}
