import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/file_widgets.dart';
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

  test('a size reads in the units and the decimal mark of the language', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final fr = lookupAppLocalizations(const Locale('fr'));
    expect(formatBytes(en, 340), '1 kB');
    expect(formatBytes(en, 1250000), '1.3 MB');
    expect(formatBytes(fr, 340000), '340 ko');
    expect(formatBytes(fr, 999999), '1,0 Mo');
    expect(formatBytes(fr, 24500000), '24,5 Mo');
    expect(fr.fileTooLarge(25), 'Ce fichier dépasse 25 Mo.');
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
