import 'dart:async';
import 'dart:convert';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/pending_requests.dart';
import 'package:iolite/src/ui/setup_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'asking_signer.dart';

class _Named implements MetadataFetcher {
  @override
  Future<Nip01Event?> fetch(String pubkey, {bool forceRefresh = false}) async =>
      Nip01Event(
        pubkey: pubkey,
        kind: 0,
        tags: const [],
        content: jsonEncode({'name': 'Zoé'}),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Services implements Services {
  @override
  final profiles = Profiles(_Named());

  @override
  final signerFactory = const Bip340SignerFactory();

  @override
  final session = ValueNotifier<Session?>(null);

  @override
  Stream<String> get bunkerAuthUrls => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends Session {
  Exception? failure;
  var setUps = 0;
  var refreshes = 0;

  _Session(super.services, super.account);

  @override
  Future<void> setUp() async {
    if (failure case final failure?) throw failure;
    setUps++;
  }

  @override
  Future<void> refresh() async => refreshes++;
}

void main() {
  Future<void> show(WidgetTester tester, Session session) async {
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SetupScreen(session: session),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('someone with a signer is told what it will ask, and has one '
      'button', (tester) async {
    final session = _Session(_Services(), AskingSigner());
    await show(tester, session);
    expect(find.text('Zoé'), findsOneWidget);
    expect(find.text('Your signer will ask you to approve.'), findsOneWidget);
    expect(find.bySubtype<FilledButton>(), findsOneWidget);
    expect(find.text('Try again'), findsNothing);

    session.failure = SignerRequestRejectedException();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.textContaining('did not answer'), findsOneWidget);

    session.failure = null;
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(session.setUps, 1);
    expect(find.textContaining('did not answer'), findsNothing);
  });

  testWidgets('the relays that did not answer are named, and asked again', (
    tester,
  ) async {
    final session =
        _Session(
            _Services(),
            const Bip340SignerFactory().createWithNewKeyPair(),
          )
          ..silentRelays = [
            RelayUrl.parse('wss://one.test'),
            RelayUrl.parse('wss://two.test'),
          ];
    await show(tester, session);
    expect(
      find.textContaining(
        '2 of your relays did not answer: one.test, two.test.',
      ),
      findsOneWidget,
    );
    // iolite holds this identity, which has no signer to ask
    expect(find.textContaining('Your signer'), findsNothing);

    await tester.tap(find.text('Try again'));
    expect(session.refreshes, 1);
    expect(session.setUps, 0);
  });

  testWidgets('a data key the user already has is one link away, with a '
      'warning before a bunker is connected', (tester) async {
    await show(tester, _Session(_Services(), AskingSigner()));
    expect(find.text('Paste a bunker address'), findsNothing);

    await tester.tap(find.text('I already have the backup of my messages'));
    await tester.pumpAndSettle();
    expect(find.text('Create a key on this device'), findsNothing);
    await tester.tap(find.text('Paste a bunker address'));
    await tester.pumpAndSettle();
    expect(find.textContaining('not your identity'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Connect'), findsOneWidget);
  });

  testWidgets('a request that waits in the signer does not cover the title of '
      'the setup', (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final services = _Services();
    final signer = AskingSigner();
    final session = services.session.value = Session(services, signer)
      ..status = SessionStatus.needsDataKey;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) =>
            PendingRequests(services: services, child: child!),
        home: SetupScreen(session: session),
      ),
    );
    await tester.pumpAndSettle();
    final title = find.text('One last step');
    final before = tester.getTopLeft(title);

    signer.ask();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    final card = find.ancestor(
      of: find.text('Approve the request in your identity signer'),
      matching: find.byType(Card),
    );
    expect(
      tester.getTopLeft(title).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(card).dy),
    );

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    expect(tester.getTopLeft(title), before);
  });
}
