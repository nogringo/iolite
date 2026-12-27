import 'dart:async';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/file_server_repair.dart';
import 'package:iolite/src/link_previews.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/message_relay_checks.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/server_list_editor.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/keys_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_blossom.dart';
import 'local_chat.dart';
import 'local_only.dart';

const _pictures = 'https://pictures.test';
const _mine = 'https://mine.test';
const _offered = 'https://offered.test';

class _Services implements Services {
  @override
  final LinkPreviews? linkPreviews = null;

  @override
  final Profiles profiles = Profiles(NoProfile());

  @override
  final FakeRelayInfo relayInfo = FakeRelayInfo();

  @override
  final RelayManager relayManager = RelayManager(
    nostrTransportFactory: webSocketTransportFactory(),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends Session {
  _Session(super.services, super.account);

  @override
  MessageRelayChecks get messageRelayChecks => NoDoubts(services.relayManager);

  @override
  FileServerRepair get fileServerRepair =>
      FileServerRepair(this, recommended: const [_offered], others: const []);
}

void main() {
  testWidgets('one press replaces a file server that refuses the files of the '
      'user, and the details name it', (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // the relays are on this machine: a widget test refuses every connection
    HttpOverrides.global = LocalOnly();
    FlutterSecureStorage.setMockInitialValues({});
    final alice = const Bip340SignerFactory().createWithNewKeyPair();
    final blossom = FakeBlossom([_pictures, _mine, _offered])
      ..picturesOnly.add(_pictures)
      ..telling.add(_pictures);
    final relay = MockRelay();
    final list = await tester.runAsync(
      () => alice.sign(
        Nip01Event(
          pubkey: alice.publicKey,
          kind: 10063,
          tags: const [
            ['server', _pictures],
            ['server', _mine],
          ],
          content: '',
        ),
      ),
    );
    await tester.runAsync(() => relay.start(events: [list!]));
    final (ChatService chat, close) = (await tester.runAsync(
      () => openChat(relay, identity: alice, blossom: blossom),
    ))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(done(), isTrue);
    }

    final session = _Session(_Services(), alice)
      ..chat = chat
      ..dataSigners = chat.dataSigners
      ..blossomServers = ServerListEditor(
        identity: alice,
        fetcher: BlossomServersFetcher(
          reqs: chat.reqs,
          relays: [relay.url],
          timeout: const Duration(minutes: 1),
          maxAge: Duration.zero,
        ),
        queue: chat.queue,
        indexers: [relay.url],
        onSaved: chat.useFileServers,
      );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(session: session, links: NostrLinks()),
      ),
    );
    await tester.pump();
    final notice = find.text('The files you send may not arrive.');
    expect(notice, findsNothing);

    await tester.runAsync(chat.start);
    await until(() => notice.evaluate().isNotEmpty);
    await tester.tap(find.text('Details'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(KeysScreen), findsOneWidget);
    expect(find.text('Problem with pictures.test'), findsOneWidget);
    final refusal = find.textContaining('Refuses the files you send');
    await until(() => refusal.evaluate().isNotEmpty);
    expect(refusal, findsOneWidget);
    expect(find.text('mine.test'), findsOneWidget);
    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    await tester.tap(find.text('Repair'));
    await until(() => notice.evaluate().isEmpty);
    expect(find.text('Repair'), findsNothing);
    List<Object?> published() => [
      for (final event in relay.matchingEvents(
        Filter(authors: [chat.me], kinds: [10063]),
      ))
        ...event.tags,
    ];
    await until(() => '${published()}' != '${list!.tags}');
    expect(published(), [
      ['server', _mine],
      ['server', _offered],
    ]);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(session.services.relayManager.dispose);
    await tester.runAsync(relay.stop);
    await letSocketsClose(tester);
  });
}
