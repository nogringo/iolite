import 'package:dostr_core/dostr_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/relay_note.dart';
import 'package:iolite/src/ui/relays_dialog.dart';
import 'package:material_ui/material_ui.dart';

import 'local_chat.dart';

class _Services implements Services {
  @override
  final Profiles profiles = Profiles(NoProfile());

  @override
  final FakeRelayInfo relayInfo = FakeRelayInfo();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _relays = ['wss://a.example.com', 'wss://b.example.com'];
const _offered = 'wss://c.example.com';

void main() {
  final checked = <String>[];
  List<String>? saved;

  setUp(() {
    checked.clear();
    saved = null;
  });

  Future<void> open(
    WidgetTester tester, {
    Size size = const Size(800, 600),
    double textScale = 1,
    double keyboard = 0,
    String? replacing,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showRelaysDialog(
              context,
              services: _Services(),
              title: 'Relays',
              helper: 'What they are for.',
              initial: _relays,
              offered: const {
                'Recommended': [_offered],
              },
              folded: {
                'Others': [for (var i = 0; i < 12; i++) 'wss://$i.example.com'],
              },
              replacing: replacing == null ? null : RelayUrl.parse(replacing),
              check: (relay) async {
                checked.add(relay);
                return (level: RelayNoteLevel.good, text: 'Fine');
              },
              onSave: (relays) async => saved = relays,
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  final leaves = find.text('Will be removed when you save');
  final save = find.widgetWithText(FilledButton, 'Save relays');
  bool canSave(WidgetTester tester) =>
      tester.widget<FilledButton>(save).onPressed != null;

  testWidgets('a relay removed stays on its row until the save, and can be '
      'kept in its place', (tester) async {
    await open(tester);
    expect(leaves, findsNothing);
    expect(canSave(tester), isFalse);

    await tester.tap(find.byTooltip('Remove a.example.com'));
    await tester.pumpAndSettle();
    expect(find.text('a.example.com'), findsOneWidget);
    expect(leaves, findsOneWidget);
    expect(canSave(tester), isTrue);

    await tester.tap(find.byTooltip('Keep a.example.com'));
    await tester.pumpAndSettle();
    expect(leaves, findsNothing);
    expect(canSave(tester), isFalse);
    // it never left, so there is nothing to find out about it
    expect(checked, isEmpty);

    await tester.tap(find.byTooltip('Remove a.example.com'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'a.example.com');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(leaves, findsNothing);
    expect(find.byTooltip('Remove a.example.com'), findsOneWidget);
    expect(checked, isEmpty);
  });

  testWidgets('a relay to replace shows as leaving, next to the one that takes '
      'its place', (tester) async {
    await open(tester, replacing: _relays.first);
    expect(find.byTooltip('Keep a.example.com'), findsOneWidget);
    expect(leaves, findsOneWidget);

    final add = find.byTooltip('Add c.example.com');
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(checked, [_offered]);
    // one that was never saved leaves at once, and is offered again
    await tester.tap(find.byTooltip('Remove c.example.com'));
    await tester.pumpAndSettle();
    expect(leaves, findsOneWidget);
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pumpAndSettle();

    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved, [_relays.last, _offered]);
    expect(save, findsNothing);
  });

  testWidgets('the title stays while the relays scroll', (tester) async {
    await open(tester);
    final title = find.text('Relays');
    final before = tester.getRect(title);
    await tester.tap(find.text('Others'));
    await tester.pumpAndSettle();
    final last = find.byTooltip('Add 11.example.com');
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
    expect(title.hitTestable(), findsOneWidget);
    expect(tester.getRect(title).left, before.left);
    expect(find.text('What they are for.').hitTestable(), findsNothing);
  });

  testWidgets('the relays keep room above the keyboard on a small screen, and '
      'with a large text', (tester) async {
    for (final (size, textScale, keyboard) in const [
      (Size(320, 568), 1.0, 253.0),
      (Size(667, 375), 1.0, 200.0),
      (Size(320, 568), 2.0, 253.0),
      (Size(390, 844), 2.0, 336.0),
    ]) {
      await open(tester, size: size, textScale: textScale, keyboard: keyboard);
      expect(tester.takeException(), isNull, reason: '$size x$textScale');
      final last = find.byTooltip('Add c.example.com');
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      expect(last.hitTestable(), findsOneWidget, reason: '$size x$textScale');
      await tester.pumpWidget(const SizedBox());
    }
  });
}
