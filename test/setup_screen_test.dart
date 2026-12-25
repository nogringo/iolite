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

/// A signer that waits for the user, on another device.
class _Asking implements NostrSigner {
  final _requests = StreamController<List<PendingSignerRequest>>.broadcast();

  @override
  final publicKey = 'a' * 64;

  @override
  var pendingRequests = <PendingSignerRequest>[];

  @override
  Stream<List<PendingSignerRequest>> get pendingRequestsStream =>
      _requests.stream;

  void ask() => _requests.add(
    pendingRequests = [
      PendingSignRequest(
        id: '1',
        createdAt: DateTime(2026),
        signerPubkey: publicKey,
        event: Nip01Event(
          pubkey: publicKey,
          kind: 1,
          tags: const [],
          content: '',
        ),
      ),
    ],
  );

  @override
  bool cancelRequest(String requestId) {
    _requests.add(pendingRequests = []);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('the setup names the identity, puts a new key first, and warns '
      'before a bunker is connected', (tester) async {
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final session = Session(
      _Services(),
      const Bip340SignerFactory().createWithNewKeyPair(),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SetupScreen(session: session),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Zoé'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('Create a key on this device'),
        matching: find.bySubtype<FilledButton>(),
      ),
      findsOneWidget,
    );
    // iolite holds this identity, which has no signer to ask
    expect(find.textContaining('Your signer will ask you'), findsNothing);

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
    final signer = _Asking();
    final session = services.session.value = Session(services, signer);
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
    final title = find.text('Add a data key');
    final before = tester.getTopLeft(title);
    expect(find.textContaining('Your signer will ask you'), findsOneWidget);

    signer.ask();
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
