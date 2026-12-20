import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/signer_form.dart';
import 'package:iolite/src/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

class _Services implements Services {
  @override
  final signerFactory = const Bip340SignerFactory();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('a new data key is copied, then used', (tester) async {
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
    final services = _Services();
    PickedSigner? picked;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: SignerForm(
              services: services,
              axis: KeyAxis.data,
              allowCreate: true,
              onSigner: (signer) async => picked = signer,
            ),
          ),
        ),
      ),
    );
    Color? fillOf(String label) => tester
        .widget<Material>(
          find
              .ancestor(of: find.text(label), matching: find.byType(Material))
              .first,
        )
        .color;

    await tester.tap(find.text('Create a key on this device'));
    await tester.pumpAndSettle();
    final colors = Theme.of(tester.element(find.byType(SignerForm)))
        .colorScheme;
    expect(fillOf('Copy nsec'), colors.primary);
    expect(fillOf('I saved it'), colors.secondaryContainer);

    await tester.tap(find.text('Copy nsec'));
    await tester.pumpAndSettle();
    expect(fillOf('Copied'), colors.secondaryContainer);
    expect(fillOf('I saved it'), colors.primary);

    await tester.tap(find.text('I saved it'));
    await tester.pumpAndSettle();
    final key = Nsec.decode(copied!).privateKey;
    expect(
      picked!.signer.publicKey,
      services.signerFactory.create(key).publicKey,
    );
    expect(picked!.backupDue, isFalse);
  });

  testWidgets('a data key to back up later is used at the first tap', (
    tester,
  ) async {
    PickedSigner? picked;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: SignerForm(
              services: _Services(),
              axis: KeyAxis.data,
              allowCreate: true,
              backUpLater: true,
              onSigner: (signer) async => picked = signer,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Fastest. You back it up later.'), findsOneWidget);

    await tester.tap(find.text('Create a key on this device'));
    await tester.pumpAndSettle();
    expect(picked!.backupDue, isTrue);
    expect(find.text('Copy nsec'), findsNothing);
  });
}
