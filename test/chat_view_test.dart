import 'dart:async';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/chat_store.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';
import 'package:iolite/src/data_keys/data_signers.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/signers/signer_codec.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_blossom.dart';

const _factory = Bip340SignerFactory();

class _NoProfile implements MetadataFetcher {
  @override
  Future<Nip01Event?> fetch(String pubkey, {bool forceRefresh = false}) async =>
      null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A chat with one data key, and what to close once done with it.
Future<(ChatService, Future<void> Function())> _chat(MockRelay relay) async {
  final identity = _factory.createWithNewKeyPair();
  final dataKey = _factory.createWithNewKeyPair();
  final relayManager = RelayManager(
    nostrTransportFactory: webSocketTransportFactory(),
  );
  final reqs = RelayReqs(
    relayManager: relayManager,
    eventVerifier: Bip340EventVerifier(),
  );
  final nip65 = Nip65Fetcher(reqs: reqs);
  final dmRelays = DmRelaysFetcher(reqs: reqs, nip65Fetcher: nip65);
  final blossomServers = BlossomServersFetcher(reqs: reqs, nip65Fetcher: nip65);
  final signers = DataSigners(
    storage: const FlutterSecureStorage(),
    identityPubkey: identity.publicKey,
    codec: SignerCodec(
      relayReqs: reqs,
      relayPublishes: RelayPublishes(relayManager: relayManager),
      signerFactory: _factory,
      bunkerAuthCallback: (_) {},
    ),
    cache: MemoryDecryptionCache(),
  );
  await signers.add(dataKey);
  final queue = PublishQueue.withDostr(
    relayManager,
    store: MemoryPublishQueueStore(),
    relayListFn: fetcherUrlListFn(
      nip65: nip65,
      dmRelays: dmRelays,
      blossomServers: blossomServers,
    ),
  )..start();
  final chat = ChatService(
    identity: identity,
    dataSigners: signers,
    giftWrap: GiftWrap(
      signer: () => identity,
      eventVerifier: Bip340EventVerifier(),
      signerFactory: _factory,
    ),
    reqs: reqs,
    queue: queue,
    dmRelaysFetcher: dmRelays,
    blossom: Blossom(httpClient: FakeBlossom(const []).client),
    blossomServers: blossomServers,
    store: ChatStore(SqliteLocalStore.inMemory()),
    list: DataKeyList(
      keys: [DataKey(pubkey: dataKey.publicKey, scope: kDmScope)],
      relays: [relay.url],
    ),
  );
  return (
    chat,
    () async {
      await chat.close();
      await queue.dispose();
      await relayManager.dispose();
    },
  );
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('a message the user sent is edited and deleted from its menu', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => _chat(relay)))!;
    // what the taps start waits for the relay and for the timers of the test
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    final long = 'a message that is long enough to wrap ' * 4;
    await tester.runAsync(() async {
      await chat.send({chat.me}, 'kept');
      await chat.send({chat.me}, long);
    });
    final conversation = chat.conversationWith({chat.me});

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(_NoProfile()),
            conversation: conversation,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('Message actions'), findsNWidgets(2));

    Future<void> openMenuOf(String content) async {
      await tester.tap(
        find.descendant(
          of: find
              .ancestor(of: find.text(content), matching: find.byType(Row))
              .first,
          matching: find.byTooltip('Message actions'),
        ),
      );
      await tester.pumpAndSettle();
    }

    await openMenuOf('kept');
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.text('Edit message'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'changed');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await until(() => find.text('Edit message').evaluate().isEmpty);
    await tester.pumpAndSettle();
    expect(find.text('kept'), findsNothing);
    expect(find.text('changed'), findsOneWidget);
    expect(conversation.messages, hasLength(2));

    await openMenuOf(long);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this message?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await until(() => conversation.messages.length == 1);
    await tester.pumpAndSettle();
    expect(find.text(long), findsNothing);
    expect(find.text('changed'), findsOneWidget);
    expect(find.text('Delete this message?'), findsNothing);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('a message gets a reaction from its menu, and loses it from the '
      'reaction', (tester) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => _chat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    await tester.runAsync(() => chat.send({chat.me}, 'hello'));
    final conversation = chat.conversationWith({chat.me});
    final message = conversation.last!;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(_NoProfile()),
            conversation: conversation,
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Message actions'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('React with 👍'));
    await until(() => chat.reactionsOf(message).isNotEmpty);
    await tester.pumpAndSettle();
    expect(find.text('👍'), findsOneWidget);
    expect(find.bySemanticsLabel('👍, 1 reaction, yours included'), findsOne);

    await tester.tap(find.byTooltip('Message actions'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Remove your 👍'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    await tester.tap(find.text('👍'));
    await until(() => chat.reactionsOf(message).isEmpty);
    await tester.pumpAndSettle();
    expect(find.text('👍'), findsNothing);
    expect(find.text('hello'), findsOneWidget);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('a message is answered from its menu, and the answer quotes '
      'it', (tester) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => _chat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    await tester.runAsync(() => chat.send({chat.me}, 'hello'));
    final conversation = chat.conversationWith({chat.me});
    final message = conversation.last!;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(_NoProfile()),
            conversation: conversation,
          ),
        ),
      ),
    );
    await tester.pump();

    Future<void> startReply() async {
      await tester.tap(find.byTooltip('Message actions').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reply'));
      await tester.pumpAndSettle();
    }

    await startReply();
    expect(find.text('Replying to yourself'), findsOneWidget);
    // in its bubble and above the field
    expect(find.text('hello'), findsNWidgets(2));
    await tester.tap(find.byTooltip('Cancel the reply'));
    await tester.pumpAndSettle();
    expect(find.text('Replying to yourself'), findsNothing);
    expect(find.text('hello'), findsOneWidget);

    await startReply();
    await tester.enterText(find.byType(TextField), 'hi back');
    await tester.tap(find.byTooltip('Send'));
    await until(() => conversation.messages.length == 2);
    await tester.pumpAndSettle();
    final answer = conversation.messages.singleWhere((m) => m != message);
    expect(answer.replyTo, message.id);
    expect(find.text('Replying to yourself'), findsNothing);
    // in its bubble and at the top of the answer
    expect(find.text('hello'), findsNWidgets(2));
    expect(
      find.bySemanticsLabel(RegExp('^You, in reply to You: hello, hi back, ')),
      findsOne,
    );
    expect(tester.takeException(), isNull);

    // the quote goes with the message it shows
    unawaited(chat.deleteMessage(message));
    await until(() => conversation.messages.length == 1);
    await tester.pumpAndSettle();
    expect(find.text('hello'), findsNothing);
    expect(find.text('hi back'), findsOneWidget);
    expect(find.text('Original message unavailable'), findsOneWidget);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });
}
