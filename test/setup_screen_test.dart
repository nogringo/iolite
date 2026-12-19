import 'dart:convert';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/l10n.dart';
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

    await tester.tap(find.text('Paste a bunker address'));
    await tester.pumpAndSettle();
    expect(find.textContaining('not your identity'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Connect'), findsOneWidget);
  });
}
