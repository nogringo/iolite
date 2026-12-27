import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/main.dart';
import 'package:iolite/src/language.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';
import 'package:iolite/src/ui/identity_menu.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_call_link.dart';
import 'fake_calls.dart';
import 'local_chat.dart';

class _Services implements Services {
  @override
  final Language language;
  @override
  final session = ValueNotifier<Session?>(null);
  @override
  final profiles = Profiles(NoProfile());
  @override
  final identities = const [];
  @override
  final links = NostrLinks();
  @override
  final calls = fakeCallsOf(FakeCallChat(), FakeCallLinks());

  _Services(this.language);

  @override
  Stream<String> get bunkerAuthUrls => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends ChangeNotifier implements Session {
  @override
  final Services services;
  @override
  final pubkey = 'a' * 64;

  _Session(this.services);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late LocalStore store;

  setUp(() => store = SqliteLocalStore.inMemory());
  tearDown(() => store.close());

  test('the picked language is there at the next launch', () async {
    final language = await Language.load(store);
    expect(language.value, isNull);

    await language.pick(const Locale('fr'));
    expect((await Language.load(store)).value, const Locale('fr'));

    await language.pick(const Locale('pt', 'BR'));
    expect((await Language.load(store)).value, const Locale('pt', 'BR'));

    await language.pick(null);
    expect((await Language.load(store)).value, isNull);
  });

  test(
    'a saved language iolite no longer has gives way to the system',
    () async {
      await (await Language.load(store)).pick(const Locale('ko'));
      expect((await Language.load(store)).value, isNull);
    },
  );

  testWidgets('the login screen changes the language of the app', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final language = await Language.load(store);
    await tester.pumpWidget(IoliteApp(services: _Services(language)));
    await tester.pumpAndSettle();
    expect(find.text('Get started'), findsOneWidget);

    await tester.tap(find.byTooltip('Language'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Français'));
    await tester.pumpAndSettle();
    expect(find.text('Langue du système'), findsOneWidget);
    expect(find.text('Commencer'), findsOneWidget);
    expect(language.value, const Locale('fr'));

    // the keyboard goes back up through each language, then to the system
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    final above = AppLocalizations.supportedLocales
        .takeWhile((locale) => locale != const Locale('fr'))
        .toList();
    for (final locale in [...above.reversed, null]) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(language.value, locale);
    }

    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('the account menu opens the choice of the language', (
    tester,
  ) async {
    final language = await Language.load(store);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Material(
          child: IdentityMenu(session: _Session(_Services(language))),
        ),
      ),
    );

    await tester.tap(find.byTooltip('Account'));
    await tester.pumpAndSettle();
    // the settings hold it once the account is set up
    expect(find.text('Delete account'), findsOneWidget);
    await tester.tap(find.text('Language'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Français'));
    await tester.pump();
    expect(language.value, const Locale('fr'));
  });
}
