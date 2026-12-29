import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip55/dostr_nip55.dart';
import 'package:flutter/services.dart' show appBuildName;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/calls/call_relays.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';
import 'package:iolite/src/data_keys/data_signers.dart';
import 'package:iolite/src/profile_editor.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/settings_screen.dart';
import 'package:iolite/src/ui/theme.dart';
import 'package:iolite/src/updates.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_hidden_address.dart';
import 'fake_language.dart';
import 'local_chat.dart';

class _Services implements Services {
  @override
  final profiles = Profiles(NoProfile());
  @override
  final language = FakeLanguage();
  @override
  final hiddenAddress = FakeHiddenAddress();
  @override
  final callRelays = CallRelays(
    MockClient((_) async => http.Response('{"name":"a relay"}', 200)),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Chat extends ChangeNotifier implements ChatService {
  @override
  final identityRelays = [RelayUrl.parse('wss://relay.example')];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OneDataSigner implements DataSigners {
  final NostrSigner _signer;

  _OneDataSigner(this._signer);

  @override
  NostrSigner? signerOf(String pubkey) =>
      pubkey == _signer.publicKey ? _signer : null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends ChangeNotifier implements Session {
  @override
  final Services services;
  @override
  final pubkey = 'a' * 64;
  @override
  final ChatService chat = _Chat();
  @override
  ProfileEditor? get profile => null;
  @override
  NostrSigner account = const Bip340SignerFactory().createWithNewKeyPair();
  @override
  DataSigners? dataSigners;
  @override
  DataKeyList list = const DataKeyList();
  @override
  var backupDue = false;
  @override
  bool get identityBackupDue => backupDue;

  _Session(this.services);

  /// Has a signer app hold the identity.
  void moveToSigner() => account = Nip55Signer(
    publicKey: account.publicKey,
    signerApp: const Nip55SignerApp(package: 'com.example.signer'),
  );

  @override
  Future<void> backupSaved() async {
    backupDue = false;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Services services;
  late _Session session;

  void name(String name) => services.profiles.show(
    Nip01Event(
      pubkey: session.pubkey,
      kind: 0,
      tags: const [],
      content: '{"name":"$name"}',
    ),
  );

  Future<void> show(
    WidgetTester tester, {
    required double width,
    double textScale = 1,
    Updates? updates,
  }) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ValueListenableBuilder(
        valueListenable: services.language,
        builder: (_, locale, _) => MaterialApp(
          theme: IoliteTheme.light,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: SettingsScreen(session: session, updates: updates),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  setUp(() {
    services = _Services();
    session = _Session(services);
  });

  testWidgets('the profile row shows whose settings these are', (tester) async {
    await show(tester, width: 1200);
    expect(find.text(shortNpub(session.pubkey)), findsOneWidget);

    name('Alice');
    await tester.pumpAndSettle();
    expect(find.text('Alice'), findsOneWidget);
    // in line with the rows that have an icon
    expect(
      tester.getTopLeft(find.text('Edit profile')).dx,
      tester.getTopLeft(find.text('Language')).dx,
    );
  });

  testWidgets('the account is backed up from here, as often as asked', (
    tester,
  ) async {
    session.backupDue = true;
    await show(tester, width: 1200);
    expect(find.text('Not backed up yet'), findsOneWidget);

    await tester.tap(find.text('Back up account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('I saved it'));
    await tester.pumpAndSettle();
    expect(find.text('Not backed up yet'), findsNothing);
    expect(find.text('Backed up'), findsOneWidget);

    await tester.tap(find.text('Back up account'));
    await tester.pumpAndSettle();
    expect(find.text('Copy the backup'), findsOneWidget);
  });

  testWidgets('the backup is only for the keys iolite holds', (tester) async {
    session.moveToSigner();
    await show(tester, width: 1200);
    expect(find.textContaining('Back up'), findsNothing);

    final dataKey = const Bip340SignerFactory().createWithNewKeyPair();
    session
      ..list = DataKeyList(
        keys: [DataKey(pubkey: dataKey.publicKey, scope: kDmScope)],
      )
      ..dataSigners = _OneDataSigner(dataKey);
    await show(tester, width: 1200);
    session.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Back up messages'), findsOneWidget);
    expect(find.text('Back up account'), findsNothing);
  });

  testWidgets('the keys, the relays and the servers are behind the last '
      'setting', (tester) async {
    await show(tester, width: 1200);
    final titles = find.textContaining(
      RegExp('key|relay|server', caseSensitive: false),
    );
    // the other one is of the calls
    expect(tester.widgetList<Text>(titles).map((text) => text.data), [
      contains('which cannot hear you'),
      'Keys, relays and servers. iolite takes care of them for you.',
    ]);
    expect(
      tester.getTopLeft(find.text('Advanced')).dy,
      greaterThan(tester.getTopLeft(find.text('Language')).dy),
    );
  });

  testWidgets('the language row shows the language in use', (tester) async {
    await show(tester, width: 1200);
    expect(find.text('System language'), findsOneWidget);

    // the system is in English too: only the row has something to change
    await services.language.pick(const Locale('en'));
    await tester.pumpAndSettle();
    expect(find.text('English'), findsOneWidget);

    await services.language.pick(const Locale('fr'));
    await tester.pumpAndSettle();
    expect(find.text('Français'), findsOneWidget);
  });

  testWidgets('the address is hidden in calls when asked', (tester) async {
    await show(tester, width: 1200);
    expect(services.hiddenAddress.value, isFalse);
    expect(find.textContaining('which cannot hear you'), findsOneWidget);

    await tester.tap(find.text('Hide your IP address in calls'));
    await tester.pumpAndSettle();
    expect(services.hiddenAddress.value, isTrue);
    expect(find.textContaining('you cannot call'), findsOneWidget);

    await tester.tap(find.text('Hide your IP address in calls'));
    await tester.pumpAndSettle();
    expect(services.hiddenAddress.value, isFalse);
    expect(find.textContaining('you cannot call'), findsNothing);
  });

  testWidgets('the version that runs shows, and iolite looks for the next one '
      'unless told not to', (tester) async {
    await show(tester, width: 1200);
    expect(find.text('iolite $appBuildName'), findsOneWidget);
    expect(find.text('Announce new versions'), findsNothing);

    final store = SqliteLocalStore.inMemory();
    addTearDown(store.close);
    final updates = await Updates.load(
      store: store,
      client: MockClient((_) async => http.Response('', 404)),
      source: Uri.parse('https://releases.test/latest'),
      running: '0.2.0',
    );
    await show(tester, width: 1200, updates: updates);
    await tester.tap(find.text('Announce new versions'));
    await tester.pumpAndSettle();
    expect(updates.isOn, isFalse);
    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, 'Announce new versions'),
          )
          .value,
      isFalse,
    );
  });

  testWidgets('the rows have round corners unless they reach the edges', (
    tester,
  ) async {
    Iterable<ShapeBorder?> shapes() =>
        tester.widgetList<ListTile>(find.byType(ListTile)).map((t) => t.shape);

    await show(tester, width: 1200);
    expect(shapes(), everyElement(isA<RoundedRectangleBorder>()));
    await show(tester, width: 660);
    expect(shapes(), everyElement(isNull));
  });

  testWidgets('a long name goes under the title on a phone', (tester) async {
    name('A name that is far too long for the line of a small phone');
    await show(tester, width: 320, textScale: 2);
    expect(tester.takeException(), isNull);
    expect(
      tester.getTopLeft(find.textContaining('A name')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.text('Edit profile')).dy),
    );
  });
}
