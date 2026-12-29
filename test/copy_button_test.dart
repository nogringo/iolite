import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/ui/copy_button.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/payment_card.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final copied = <String>[];

  setUp(() {
    copied.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
  });

  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null),
  );

  Future<void> pump(WidgetTester tester, Widget button) => tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: button),
    ),
  );

  Color? fill(WidgetTester tester) => tester
      .widget<Material>(
        find
            .descendant(
              of: find.byType(CopyButton),
              matching: find.byType(Material),
            )
            .first,
      )
      .color;

  for (final (name, button) in [
    ('a button', const CopyButton(text: 'npub1', label: 'Copy')),
    ('a text button', const CopyTextButton(text: 'npub1', label: 'Copy')),
    ('an icon', const CopyIconButton(text: 'npub1', tooltip: 'Copy')),
    (
      'the button of a payment',
      const CopyPaymentButton(
        text: 'npub1',
        label: 'Copy',
        foreground: Colors.black,
      ),
    ),
  ]) {
    testWidgets('$name says that it copied, then offers to copy again', (
      tester,
    ) async {
      Finder saying(String text) =>
          button is CopyIconButton ? find.byTooltip(text) : find.text(text);

      await pump(tester, button);
      await tester.tap(saying('Copy'));
      await tester.pump();
      expect(copied, ['npub1']);
      expect(saying('Copied'), findsOneWidget);
      expect(find.byIcon(Icons.check), findsOneWidget);

      await tester.pump(Copier.saysSoFor);
      expect(saying('Copied'), findsNothing);
      expect(saying('Copy'), findsOneWidget);
      expect(find.byIcon(Icons.copy), findsOneWidget);
    });
  }

  testWidgets('copying again says so for as long again', (tester) async {
    await pump(tester, const CopyTextButton(text: 'npub1', label: 'Copy'));
    await tester.tap(find.text('Copy'));
    await tester.pump();
    await tester.pump(Copier.saysSoFor * 0.75);
    await tester.tap(find.text('Copied'));
    await tester.pump();
    expect(copied, ['npub1', 'npub1']);

    await tester.pump(Copier.saysSoFor * 0.75);
    expect(find.text('Copied'), findsOneWidget);
    await tester.pump(Copier.saysSoFor * 0.25);
    expect(find.text('Copy'), findsOneWidget);
  });

  testWidgets('another text was not copied yet', (tester) async {
    await pump(tester, const CopyTextButton(text: 'npub1', label: 'Copy'));
    await tester.tap(find.text('Copy'));
    await tester.pump();
    expect(find.text('Copied'), findsOneWidget);

    await pump(tester, const CopyTextButton(text: 'npub2', label: 'Copy'));
    expect(find.text('Copy'), findsOneWidget);
  });

  testWidgets('a prominent button stands out again, unless it is done', (
    tester,
  ) async {
    var done = false;
    await pump(
      tester,
      StatefulBuilder(
        builder: (context, setState) => Column(
          children: [
            CopyButton(
              text: 'nsec1',
              label: 'Copy',
              prominent: true,
              done: done,
            ),
            TextButton(
              onPressed: () => setState(() => done = true),
              child: const Text('Next'),
            ),
          ],
        ),
      ),
    );
    final colors = Theme.of(tester.element(find.byType(CopyButton)))
        .colorScheme;
    expect(fill(tester), colors.primary);

    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();
    expect(fill(tester), colors.secondaryContainer);
    await tester.pump(Copier.saysSoFor);
    await tester.pumpAndSettle();
    expect(fill(tester), colors.primary);

    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Copy'), findsOneWidget);
    expect(fill(tester), colors.secondaryContainer);
  });
}
