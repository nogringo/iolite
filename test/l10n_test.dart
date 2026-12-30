import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/ui/message_times.dart';
import 'package:iolite/src/ui/file_widgets.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> pumpIn(WidgetTester tester, Locale locale) => tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(builder: (context) => Text(context.l10n.copied)),
    ),
  );

  testWidgets('a French device reads French', (tester) async {
    await pumpIn(tester, const Locale('fr', 'CA'));
    expect(find.text('Copié'), findsOneWidget);
    expect(
      MaterialLocalizations.of(tester.element(find.byType(Text)))
          .backButtonTooltip,
      'Retour',
    );
  });

  testWidgets('a language iolite does not have falls back to English', (
    tester,
  ) async {
    await pumpIn(tester, const Locale('ko'));
    expect(find.text('Copied'), findsOneWidget);
  });

  testWidgets('Portuguese reads as in Brazil only there', (tester) async {
    Future<String> settingsIn(Locale locale) async {
      await pumpIn(tester, locale);
      return tester.element(find.byType(Text)).l10n.settings;
    }

    expect(await settingsIn(const Locale('pt', 'BR')), 'Configurações');
    expect(await settingsIn(const Locale('pt', 'PT')), 'Definições');
  });

  test('plurals follow the rules of each language', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final fr = lookupAppLocalizations(const Locale('fr'));
    final ru = lookupAppLocalizations(const Locale('ru'));
    expect(en.relaysWithProblem(1), '1 relay has a problem');
    expect(en.relaysWithProblem(2), '2 relays have a problem');
    expect(fr.unreadCount(1), '1 non lu');
    expect(fr.unreadCount(3), '3 non lus');
    expect(fr.dataSignerWaiting(2), contains('2 demandes'));
    expect([1, 3, 5, 21].map(ru.days), [
      '1 день',
      '3 дня',
      '5 дней',
      '21 день',
    ]);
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

  testWidgets('a time follows the clock of the device, a date the language', (
    tester,
  ) async {
    final now = DateTime.now();
    int at(DateTime time) => time.millisecondsSinceEpoch ~/ 1000;
    final today = at(DateTime(now.year, now.month, now.day, 21, 41));
    final yesterday = at(DateTime(now.year, now.month, now.day - 1, 23, 55));
    final thisWeek = at(DateTime(now.year, now.month, now.day - 6, 12));
    // more than a week from now, whatever the day
    final thisYear = at(DateTime(now.year, now.month == 6 ? 7 : 6, 15, 12));
    final older = at(DateTime(2024, 12, 5, 21, 41));
    addTearDown(tester.platformDispatcher.clearAlwaysUse24HourTestValue);

    Future<List<String>> read(Locale locale, {required bool is24h}) async {
      tester.platformDispatcher.alwaysUse24HourFormatTestValue = is24h;
      // MediaQuery does not listen to the clock format alone
      tester.binding.handleMetricsChanged();
      await pumpIn(tester, locale);
      await tester.pump();
      final context = tester.element(find.byType(Text));
      return [
        for (final time in [today, yesterday, thisWeek, thisYear, older])
          formatTime(context, time),
      ];
    }

    const en = Locale('en');
    const fr = Locale('fr');
    final weekdayEn = matches(r'^[A-Z][a-z]+day$');
    final weekdayFr = matches(r'^[A-Z][a-z]+$');
    expect(await read(en, is24h: false), [
      '9:41 PM',
      'Yesterday',
      weekdayEn,
      matches(r'^(Jun|Jul) 15$'),
      'Dec 5, 2024',
    ]);
    expect(await read(en, is24h: true), [
      '21:41',
      'Yesterday',
      weekdayEn,
      matches(r'^(Jun|Jul) 15$'),
      'Dec 5, 2024',
    ]);
    expect(await read(fr, is24h: false), [
      '21:41',
      'Hier',
      weekdayFr,
      matches(r'^15 (juin|juil\.)$'),
      '5 déc. 2024',
    ]);
  });

  testWidgets('a day reads from today back, with its year when another', (
    tester,
  ) async {
    final now = DateTime.now();
    int at(DateTime time) => time.millisecondsSinceEpoch ~/ 1000;
    final days = [
      at(DateTime(now.year, now.month, now.day, 0, 5)),
      at(DateTime(now.year, now.month, now.day - 1, 23, 55)),
      // neither today nor yesterday
      at(DateTime(now.year, now.month == 6 ? 7 : 6, 15, 12)),
      at(DateTime(2024, 12, 20, 12)),
    ];

    Future<List<String>> read(Locale locale) async {
      await pumpIn(tester, locale);
      final context = tester.element(find.byType(Text));
      return [for (final day in days) formatDay(context, day)];
    }

    expect(await read(const Locale('en')), [
      'Today',
      'Yesterday',
      matches(r'^[A-Z][a-z]+, (June|July) 15$'),
      'Friday, December 20, 2024',
    ]);
    expect(await read(const Locale('fr')), [
      "Aujourd'hui",
      'Hier',
      matches(r'^[A-Z][a-z]+ 15 (juin|juillet)$'),
      'Vendredi 20 décembre 2024',
    ]);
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
