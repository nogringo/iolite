import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/config.dart';
import 'package:iolite/src/link_previews.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/push/live_connection.dart';
import 'package:iolite/src/push/message_notifications.dart';
import 'package:iolite/src/push/push_device.dart';
import 'package:iolite/src/push/push_subscriptions.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_hidden_address.dart';
import 'fake_language.dart';
import 'fake_push.dart';
import 'local_chat.dart';
import 'local_only.dart';

class _Services implements Services {
  @override
  final LinkPreviews? linkPreviews = null;

  @override
  final profiles = Profiles(NoProfile());
  @override
  final language = FakeLanguage();
  @override
  final hiddenAddress = FakeHiddenAddress();

  @override
  List<String> get identities => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends Session {
  @override
  final bool backupDue;

  _Session(super.services, super.account, {required this.backupDue});
}

void main() {
  late MockRelay relay;
  late ChatService chat;
  late Future<void> Function() closeChat;
  late FakeDevice device;
  late PushSubscriptions push;
  late bool isCalling;
  late bool isIoliteCalling;
  FakeBackground? background;
  final toOpen = ValueNotifier<NotificationTarget?>(null);

  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(done(), isTrue);
  }

  Future<void> show(
    WidgetTester tester, {
    bool withMessages = true,
    bool withRelays = true,
    bool backupDue = false,
  }) async {
    tester.view.physicalSize = const Size(500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    HttpOverrides.global = LocalOnly();
    FlutterSecureStorage.setMockInitialValues({});
    await tester.runAsync(relay.start);
    (chat, closeChat) = (await tester.runAsync(() => openChat(relay)))!;
    await tester.runAsync(() async {
      unawaited(chat.start());
      await chat.opened;
      if (withRelays) await chat.publishDmRelays([relay.url]);
      if (withMessages) await chat.send({chat.me}, 'a note');
    });
    final store = SqliteLocalStore.inMemory();
    push = PushSubscriptions(
      store: store,
      device: device,
      server: FakePushServer(device).server,
      relayManager: chat.relayManager,
      reqs: chat.reqs,
      publishes: chat.publishes,
      dmRelays: DmRelaysFetcher(
        reqs: chat.reqs,
        relays: [relay.url],
        cache: chat.dmRelaysFetcher.cache,
      ),
      client: MockClient(
        (request) async => http.Response(
          jsonEncode({
            'supported_nips': [
              if (request.url.host == Uri.parse(ioliteRelay).host
                  ? isIoliteCalling
                  : isCalling)
                '9a',
            ],
          }),
          200,
        ),
      ),
      signerNow: (_) => null,
      onPush: (_, _) {},
      patience: const Duration(milliseconds: 500),
      connection: switch (background) {
        null => null,
        final background => LiveConnection(
          store: store,
          background: background,
          relayManager: chat.relayManager,
          reqs: chat.reqs,
          signerOf: (_) => chat.identity,
          onPush: (_, _) async {},
        ),
      },
    );
    await tester.runAsync(push.open);
    final session = _Session(_Services(), chat.identity, backupDue: backupDue)
      ..chat = chat;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(
          session: session,
          links: NostrLinks(),
          push: push,
          toOpen: toOpen,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(closeChat().whenComplete(() => closed = true));
    await until(tester, () => closed);
    await tester.runAsync(relay.stop);
    await tester.pump(const Duration(seconds: 20));
  }

  setUp(() {
    relay = MockRelay();
    device = FakeDevice();
    isCalling = true;
    isIoliteCalling = false;
    background = null;
    toOpen.value = null;
  });

  final offer = find.textContaining('iolite can tell you');
  final turnOn = find.text('Turn on');

  testWidgets('one tap on the offer turns the notifications on', (
    tester,
  ) async {
    await show(tester);
    expect(offer, findsOneWidget);
    await tester.tap(turnOn);
    await until(tester, () => push.isOn(chat.me));
    await tester.pumpAndSettle();
    expect(find.textContaining('is told about new messages'), findsOneWidget);
    expect(relay.matchingEvents(Filter(kinds: [30390])), hasLength(1));

    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(offer, findsNothing);
    await close(tester);
  });

  testWidgets('nothing is offered before there is a message', (tester) async {
    await show(tester, withMessages: false);
    expect(offer, findsNothing);
    await close(tester);
  });

  testWidgets('the offer waits until no other notice needs the user', (
    tester,
  ) async {
    await show(tester, withRelays: false);
    final problem = find.textContaining('Nobody can write to you yet');
    await until(tester, () => problem.evaluate().isNotEmpty);
    expect(offer, findsNothing);

    await tester.runAsync(() => chat.publishDmRelays([relay.url]));
    await until(tester, () => problem.evaluate().isEmpty);
    expect(offer, findsOneWidget);
    await close(tester);
  });

  final backup = find.textContaining('only on this device');

  testWidgets('the backup is asked once the user answered the offer', (
    tester,
  ) async {
    await show(tester, backupDue: true);
    expect(offer, findsOneWidget);
    expect(backup, findsNothing);

    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pumpAndSettle();
    expect(offer, findsNothing);
    expect(backup, findsOneWidget);
    await close(tester);
  });

  testWidgets('the backup does not wait for an offer that waits itself', (
    tester,
  ) async {
    await show(tester, withRelays: false, backupDue: true);
    final problem = find.textContaining('Nobody can write to you yet');
    await until(tester, () => problem.evaluate().isNotEmpty);
    expect(offer, findsNothing);
    expect(backup, findsOneWidget);
    await close(tester);
  });

  testWidgets('an offer dismissed does not come back', (tester) async {
    await show(tester);
    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pumpAndSettle();
    expect(offer, findsNothing);
    expect(push.isDeclined(chat.me), isTrue);
    await close(tester);
  });

  testWidgets('the settings turn them on, then off for good', (tester) async {
    await show(tester);
    Future<void> openDialog() async {
      await tester.tap(find.byTooltip('Account'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Notifications'));
      await tester.pumpAndSettle();
    }

    await openDialog();
    expect(find.textContaining('not who wrote it'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Turn on'));
    await until(tester, () => push.isOn(chat.me));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Turn off'));
    await until(tester, () => push.isDeclined(chat.me));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, 'Turn on'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(offer, findsNothing);
    expect(device.instances, isEmpty);
    await close(tester);
  });

  testWidgets('it says what is missing, and tries again', (tester) async {
    device.installed = null;
    await show(tester);
    await tester.tap(turnOn);
    await until(tester, () => find.text('See the apps').evaluate().isNotEmpty);
    expect(find.textContaining('such as ntfy'), findsOneWidget);

    device.installed = 'ntfy';
    await tester.tap(find.text('Try again'));
    await until(tester, () => push.isOn(chat.me));
    await close(tester);
  });

  testWidgets('without an app for them, iolite stays connected', (
    tester,
  ) async {
    device.installed = null;
    final running = background = FakeBackground();
    await show(tester);
    await tester.tap(turnOn);
    await until(tester, () => push.isOn(chat.me));
    await tester.pumpAndSettle();
    expect(find.textContaining('iolite stays connected'), findsOneWidget);
    expect(find.text('Open the settings'), findsOneWidget);
    expect(running.isKept, isTrue);

    await tester.tap(find.text('Turn off'));
    await until(tester, () => push.isDeclined(chat.me));
    await tester.pumpAndSettle();
    expect(find.textContaining('would stay connected'), findsOneWidget);
    expect(find.text('See the apps'), findsOneWidget);
    expect(running.isKept, isFalse);
    await close(tester);
  });

  testWidgets('a browser that refuses is to be set in the site settings', (
    tester,
  ) async {
    device
      ..isBrowser = true
      ..isAllowed = false;
    await show(tester);
    await tester.tap(turnOn);
    await until(
      tester,
      () => find.textContaining('settings of this site').evaluate().isNotEmpty,
    );
    // a page cannot open those of its browser
    expect(find.text('Open the settings'), findsNothing);
    await close(tester);
  });

  final failure = find.text('Notifications do not work for now.');

  testWidgets('message relays that cannot are only named in the details', (
    tester,
  ) async {
    isCalling = false;
    await show(tester);
    await tester.tap(turnOn);
    await until(tester, () => failure.evaluate().isNotEmpty);
    expect(find.textContaining('relay'), findsNothing);
    expect(chat.identityRelays, [relay.url]);

    await tester.tap(find.text('Details'));
    await tester.pump();
    expect(find.textContaining('None of your message relays'), findsOneWidget);

    isCalling = true;
    await tester.tap(find.text('Try again'));
    await until(tester, () => push.isOn(chat.me));
    await close(tester);
  });

  testWidgets('the relay of iolite joins message relays that cannot', (
    tester,
  ) async {
    isCalling = false;
    isIoliteCalling = true;
    await show(tester);
    await tester.tap(turnOn);
    await until(tester, () => chat.identityRelays.length == 2);
    expect(chat.identityRelays, [relay.url, ioliteRelay]);
    // it is out of reach of the tests
    await until(tester, () => failure.evaluate().isNotEmpty);
    expect(chat.identityRelays, hasLength(2));
    await close(tester);
  });

  testWidgets('notifications that stopped are said so', (tester) async {
    await show(tester);
    await tester.runAsync(() => push.turnOn(chat.identity));
    await tester.pump(const Duration(milliseconds: 200));
    final stopped = find.textContaining('no longer told');
    expect(stopped, findsNothing);

    final instance = device.instances.keys.single;
    device.say(
      EndpointGiven(instance, FakeDevice.endpointOf(instance, '~changed')),
    );
    await until(tester, () => stopped.evaluate().isNotEmpty);
    await tester.tap(find.text('Try again'));
    await until(tester, () => push.isOn(chat.me));
    await tester.pumpAndSettle();
    expect(stopped, findsNothing);
    await close(tester);
  });

  testWidgets('a tapped notification opens its conversation', (tester) async {
    await show(tester);
    toOpen.value = (
      pubkey: chat.me,
      conversationId: conversationIdOf([chat.me]),
    );
    await until(tester, () => find.byType(ChatView).evaluate().isNotEmpty);
    expect(toOpen.value, isNull);
    await close(tester);
  });

  testWidgets('a tap waits for the identity it is for', (tester) async {
    await show(tester);
    final other = const Bip340SignerFactory().createWithNewKeyPair().publicKey;
    toOpen.value = (pubkey: other, conversationId: conversationIdOf([other]));
    await tester.pumpAndSettle();
    expect(find.byType(ChatView), findsNothing);
    expect(toOpen.value, isNotNull);
    await close(tester);
  });
}
