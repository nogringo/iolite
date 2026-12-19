import 'dart:async';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/config.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/create_identity_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/secret_box.dart';
import 'package:material_ui/material_ui.dart';

class _OpenTransport implements NostrTransport {
  final _received = StreamController<dynamic>();

  @override
  Future<void> get ready async {}

  @override
  bool get isOpen => !_received.isClosed;

  @override
  Future<void> close() async => unawaited(_received.close());

  @override
  void send(dynamic data) {}

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic) onData, {
    Function? onError,
    void Function()? onDone,
  }) => _received.stream.listen(onData, onError: onError, onDone: onDone);

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;
}

class _Services implements Services {
  @override
  final signerFactory = const Bip340SignerFactory();
  @override
  final RelayManager relayManager = RelayManager(
    nostrTransportFactory: (_) => _OpenTransport(),
  );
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

  Future<void> open(WidgetTester tester) async {
    services = _Services();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(),
      ),
    );
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(
            MaterialPageRoute<void>(
              builder: (_) => CreateIdentityScreen(services: services),
            ),
          ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a name and Enter are enough to reach the key', (tester) async {
    await open(tester);
    expect(
      find.text('Relays: relay.primal.net, relay.ditto.pub'),
      findsOneWidget,
    );

    await tester.enterText(nameField, 'Alice');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('Save your key'), findsOneWidget);

    await tester.tap(find.text('I saved it, create'));
    await tester.pumpAndSettle();
    expect(services.created.single.name, 'Alice');
    expect(services.created.single.relays, fallbackRelays);
  });

  testWidgets('going back from the key leads to the form, and keeps the key', (
    tester,
  ) async {
    await open(tester);
    String nsec() => tester.widget<SecretBox>(find.byType(SecretBox)).text;

    await tester.enterText(nameField, 'Alice');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    final shown = nsec();

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(SecretBox), findsNothing);
    expect(find.widgetWithText(TextField, 'Alice'), findsOneWidget);

    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(nsec(), shown);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(CreateIdentityScreen), findsNothing);
  });

  testWidgets('the key is masked until the user asks to see it', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    final box = find.byType(SecretBox);
    final nsec = tester.widget<SecretBox>(box).text;
    final size = tester.getSize(box);
    expect(find.text(nsec), findsNothing);
    expect(find.bySemanticsLabel('Hidden key'), findsOneWidget);

    await tester.tap(find.byTooltip('Show the key'));
    await tester.pumpAndSettle();
    expect(find.text(nsec), findsOneWidget);
    expect(tester.getSize(box), size);

    await tester.tap(find.byTooltip('Hide the key'));
    await tester.pumpAndSettle();
    expect(find.text(nsec), findsNothing);
  });

  testWidgets('copying the key moves the emphasis to what comes next', (
    tester,
  ) async {
    await open(tester);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    Color? fillOf(String label) => tester
        .widget<Material>(
          find
              .ancestor(of: find.text(label), matching: find.byType(Material))
              .first,
        )
        .color;

    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    final colors = Theme.of(tester.element(find.byType(SecretBox))).colorScheme;
    expect(fillOf('Copy nsec'), colors.primary);
    expect(fillOf('I saved it, create'), colors.secondaryContainer);

    Focus.of(tester.element(find.text('Copy nsec'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(copied, startsWith('nsec1'));
    expect(fillOf('Copied'), colors.secondaryContainer);
    expect(fillOf('I saved it, create'), colors.primary);
    expect(Focus.of(tester.element(find.text('Copied'))).hasFocus, isTrue);
  });

  testWidgets('the relays are added and removed one by one', (tester) async {
    await open(tester);
    final [kept, removed] = fallbackRelays;

    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove $removed'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Add a relay'),
      'relay.example.com',
    );
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save relays'));
    await tester.pumpAndSettle();
    expect(
      find.text('Relays: relay.primal.net, relay.example.com'),
      findsOneWidget,
    );

    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('I saved it, create'));
    await tester.pumpAndSettle();
    expect(services.created.single.relays, [kept, 'wss://relay.example.com']);
    unawaited(services.relayManager.dispose());
    await tester.pumpAndSettle();
  });
}
