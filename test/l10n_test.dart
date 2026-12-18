import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/secret_box.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> pumpIn(WidgetTester tester, Locale locale) => tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: CopyButton(text: '', label: '', copied: true, onCopied: () {}),
    ),
  );

  testWidgets('a French device reads French', (tester) async {
    await pumpIn(tester, const Locale('fr', 'CA'));
    expect(find.text('Copié'), findsOneWidget);
    expect(
      MaterialLocalizations.of(tester.element(find.byType(CopyButton)))
          .backButtonTooltip,
      'Retour',
    );
  });

  testWidgets('a language iolite does not have falls back to English', (
    tester,
  ) async {
    await pumpIn(tester, const Locale('de'));
    expect(find.text('Copied'), findsOneWidget);
  });

  test('plurals follow the rules of each language', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final fr = lookupAppLocalizations(const Locale('fr'));
    expect(en.publishRelays(1), 'Publish 1 relay');
    expect(en.publishRelays(2), 'Publish 2 relays');
    expect(fr.unreadCount(1), '1 non lu');
    expect(fr.unreadCount(3), '3 non lus');
    expect(fr.dataSignerWaiting(2), contains('2 demandes'));
  });

  test('a timer reads in its largest whole unit', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final fr = lookupAppLocalizations(const Locale('fr'));
    expect(formatTimer(en, 300), '5 minutes');
    expect(formatTimer(en, 3600), '1 hour');
    expect(formatTimer(en, 129600), '36 hours');
    expect(formatTimer(en, 2419200), '4 weeks');
    expect(formatTimer(fr, 86400), '1 jour');
    expect(formatTimer(fr, 1209600), '2 semaines');
  });
}
