import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/config.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/create_identity_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

class _Services implements Services {
  @override
  final signerFactory = const Bip340SignerFactory();
  final created = <({String name, List<String> relays})>[];

  @override
  Future<void> createIdentity({
    required String privateKey,
    required String name,
    required List<String> relays,
  }) async => created.add((name: name, relays: relays));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Services services;
  final nameField = find.widgetWithText(TextField, 'Name');
  final relaysField = find.widgetWithText(TextField, 'Relays');

  Future<void> open(WidgetTester tester) async {
    services = _Services();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: CreateIdentityScreen(services: services),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a name and Enter are enough to reach the key', (tester) async {
    await open(tester);
    expect(relaysField, findsNothing);
    expect(
      find.text('Relays: relay.primal.net, relay.ditto.pub'),
      findsOneWidget,
    );

    await tester.enterText(nameField, 'Alice');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('Save your key'), findsOneWidget);

    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(services.created.single.name, 'Alice');
    expect(services.created.single.relays, fallbackRelays);
  });

  testWidgets('a wrong relay is told on its field until it is changed', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    TextField relays() => tester.widget<TextField>(relaysField);
    expect(relays().focusNode!.hasFocus, isTrue);
    expect(relays().controller!.text, fallbackRelays.join('\n'));

    await tester.enterText(relaysField, 'https://example.com');
    await tester.tap(nameField);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(
      relays().decoration!.errorText,
      '"https://example.com" is not a relay address.',
    );
    expect(relays().focusNode!.hasFocus, isTrue);

    await tester.enterText(relaysField, 'wss://relay.example.com');
    await tester.pumpAndSettle();
    expect(relays().decoration!.errorText, isNull);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Save your key'), findsOneWidget);
  });
}
