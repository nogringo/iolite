import 'dart:async';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:dostr_nip46/dostr_nip46.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/sign_in_screen.dart';
import 'package:iolite/src/ui/signer_form.dart';
import 'package:iolite/src/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

const _factory = Bip340SignerFactory();
final _address = 'bunker://${'b' * 64}?relay=wss%3A%2F%2Frelay.example';
final _connection = BunkerConnection(
  privateKey: 'c' * 64,
  remotePubkey: 'b' * 64,
  relays: const [],
);

/// Signers that answer when the test says so.
class _Bunkers implements Bunkers {
  final asked = <String>[];
  final told = <Nip46ClientMetadata?>[];
  var accepted = Completer<BunkerConnection>();
  var signer = Completer<Nip46Signer>();

  @override
  Future<BunkerConnection> connectWithBunkerUrl(
    String bunkerUrl, {
    void Function(String url)? authCallback,
    Nip46ClientMetadata? clientMetadata,
    Future<void>? cancel,
  }) {
    if (!bunkerUrl.startsWith('bunker://')) {
      throw ArgumentError('Invalid bunker URL scheme');
    }
    asked.add(bunkerUrl);
    told.add(clientMetadata);
    return Future.any([
      accepted.future,
      cancel!.then((_) => throw const BunkerConnectCancelledException()),
    ]);
  }

  final invited = <NostrConnect>[];

  @override
  NostrConnect createNostrConnect({
    required List<RelayUrl> relays,
    Nip46ClientMetadata? clientMetadata,
  }) {
    final key = _factory.generateKeyPair();
    return NostrConnect(
      relays: relays,
      privateKey: key.privateKey,
      publicKey: key.publicKey,
      clientMetadata: clientMetadata,
    );
  }

  @override
  Future<BunkerConnection> connectWithNostrConnect(
    NostrConnect nostrConnect, {
    Future<void>? cancel,
  }) {
    invited.add(nostrConnect);
    told.add(nostrConnect.clientMetadata);
    return Future.any([
      accepted.future,
      cancel!.then((_) => throw const BunkerConnectCancelledException()),
    ]);
  }

  @override
  Future<Nip46Signer> createSigner(
    BunkerConnection connection, {
    void Function(String url)? authCallback,
    EventVerifier? verifier,
    Duration timeout = Nip46Signer.defaultConnectTimeout,
  }) => signer.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Signer implements Nip46Signer {
  var disposed = false;

  @override
  final publicKey = 'a' * 64;

  @override
  Future<void> dispose() async => disposed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Services implements Services {
  @override
  final _Bunkers bunkers = _Bunkers();

  @override
  final signerFactory = _factory;

  final loggedIn = <NostrSigner>[];

  @override
  void addBunkerAuthUrl(String url) {}

  @override
  Future<void> login(
    NostrSigner signer, {
    List<NostrSigner> dataKeys = const [],
  }) async => loggedIn.add(signer);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Services services;

  Future<void> open(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    // not in setUp, whose futures complete outside of the clock of the test
    services = _Services();
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => SignInScreen(services: services),
              ),
            ),
            child: const Text('Welcome'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Welcome'));
    await tester.pumpAndSettle();
  }

  Future<void> pick(WidgetTester tester, String choice) async {
    await tester.ensureVisible(find.text(choice));
    await tester.tap(find.text(choice));
    await tester.pumpAndSettle();
  }

  Future<void> askBunker(WidgetTester tester) async {
    await pick(tester, 'Paste a bunker address');
    await tester.enterText(find.byType(TextField), _address);
    await tester.pump();
    await tester.tap(find.text('Connect'));
    await tester.pump();
  }

  Future<void> goBack(WidgetTester tester) async {
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
  }

  bool isEnabled(WidgetTester tester, String choice) => tester
      .widget<ListTile>(
        find.ancestor(of: find.text(choice), matching: find.byType(ListTile)),
      )
      .enabled;

  testWidgets('a step has its own title, and one way back to the choices', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('Log in'), findsOneWidget);

    await pick(tester, 'Paste a bunker address');
    expect(find.text('Log in'), findsNothing);
    expect(find.text('Paste a bunker address'), findsOneWidget);
    expect(
      find.text('The bunker:// address your signer gives you.'),
      findsOneWidget,
    );
    expect(find.text('Back'), findsNothing);

    await goBack(tester);
    expect(find.text('Log in'), findsOneWidget);

    await pick(tester, 'Paste an nsec or a backup');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Log in'), findsOneWidget);

    await goBack(tester);
    expect(find.byType(SignInScreen), findsNothing);
  });

  testWidgets('going back gives up on a bunker that does not answer', (
    tester,
  ) async {
    await open(tester);
    await askBunker(tester);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    await goBack(tester);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(isEnabled(tester, 'Show a QR code'), isTrue);

    services.bunkers.accepted.complete(_connection);
    await tester.pumpAndSettle();
    expect(services.loggedIn, isEmpty);
    expect(find.text('Log in'), findsOneWidget);
  });

  testWidgets('a signer that comes after the user went back is not used', (
    tester,
  ) async {
    await open(tester);
    services.bunkers.accepted.complete(_connection);
    await askBunker(tester);
    await goBack(tester);
    await goBack(tester);

    final late = _Signer();
    services.bunkers.signer.complete(late);
    await tester.pumpAndSettle();
    expect(services.loggedIn, isEmpty);
    expect(late.disposed, isTrue);
  });

  testWidgets('Enter connects, and an empty address cannot be sent', (
    tester,
  ) async {
    await open(tester);
    await pick(tester, 'Paste a bunker address');
    final connect = find.widgetWithText(FilledButton, 'Connect');
    expect(tester.widget<FilledButton>(connect).enabled, isFalse);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    expect(services.bunkers.asked, isEmpty);

    await tester.enterText(find.byType(TextField), _address);
    await tester.pump();
    expect(tester.widget<FilledButton>(connect).enabled, isTrue);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    expect(services.bunkers.asked, [_address]);

    final signer = _Signer();
    services.bunkers.signer.complete(signer);
    services.bunkers.accepted.complete(_connection);
    await tester.pumpAndSettle();
    expect(services.loggedIn, [signer]);
    expect(find.byType(SignInScreen), findsNothing);
  });

  testWidgets('a bunker is told what everyday use asks of the identity', (
    tester,
  ) async {
    await open(tester);
    await askBunker(tester);
    await goBack(tester);
    await tester.tap(find.text('Show a QR code'));
    await tester.pump();
    final [ofAddress, ofCode] = services.bunkers.told;
    expect(ofCode!.perms, ofAddress!.perms);
    expect(
      ofCode.perms,
      containsAll([
        'nip44_encrypt',
        'nip44_decrypt',
        'sign_event:13',
        'sign_event:22242',
        'sign_event:25050',
      ]),
    );
    for (final kind in [0, 3, 5, 62, 10002, 10050]) {
      expect(ofCode.perms, isNot(contains('sign_event:$kind')));
    }
    await goBack(tester);
  });

  testWidgets('the bunker of a data key is told of its events alone', (
    tester,
  ) async {
    services = _Services();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: SignerForm(
              services: services,
              axis: KeyAxis.data,
              onSigner: (_) async {},
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Show a QR code'));
    await tester.pump();
    final perms = services.bunkers.told.single!.perms;
    expect(perms, containsAll(['sign_event:78', 'sign_event:30078']));
    expect(perms, isNot(contains('sign_event:13')));
  });

  testWidgets('Enter uses a pasted nsec', (tester) async {
    await open(tester);
    await pick(tester, 'Paste an nsec or a backup');
    final key = _factory.generateKeyPair();
    await tester.enterText(
      find.byType(TextField),
      Nsec(key.privateKey).encode(),
    );
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(services.loggedIn.single.publicKey, key.publicKey);
  });

  testWidgets('what cannot be read is said in the language of the app', (
    tester,
  ) async {
    await open(tester, locale: const Locale('fr'));
    await pick(tester, 'Coller une adresse bunker');
    await tester.enterText(find.byType(TextField), 'https://example.com');
    await tester.pump();
    await tester.tap(find.text('Connecter'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining("Ce n'est pas une adresse bunker://"),
      findsOneWidget,
    );

    await goBack(tester);
    await pick(tester, 'Coller un nsec ou une sauvegarde');
    expect(find.textContaining("Ce n'est"), findsNothing);
    await tester.enterText(find.byType(TextField), 'nsec1abc');
    await tester.pump();
    await tester.tap(find.text('Utiliser cette clé'));
    await tester.pumpAndSettle();
    expect(find.textContaining("Ce n'est ni un nsec"), findsOneWidget);
  });

  group('a signer of this device', () {
    const desktops = TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    });
    late List<String> opened;
    late bool opens;

    setUp(() {
      opened = [];
      opens = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/url_launcher'),
            (call) async {
              opened.add((call.arguments as Map)['url'] as String);
              return opens;
            },
          );
    });

    // the progress of the wait never settles
    Future<void> openSigner(WidgetTester tester) async {
      await tester.tap(find.text('Open my signer'));
      await tester.pump();
      await tester.pump();
    }

    testWidgets('opens with the invitation, and logs in once it accepts', (
      tester,
    ) async {
      await open(tester);
      await openSigner(tester);
      final invitation = services.bunkers.invited.single;
      expect(opened, [invitation.nostrConnectURL]);
      expect(find.text('Log in'), findsNothing);
      expect(
        find.text('Accept iolite in your signer, then come back here.'),
        findsOneWidget,
      );
      expect(find.text('Get Peridot'), findsNothing);

      final signer = _Signer();
      services.bunkers.signer.complete(signer);
      services.bunkers.accepted.complete(_connection);
      await tester.pumpAndSettle();
      expect(services.loggedIn, [signer]);
      expect(find.byType(SignInScreen), findsNothing);
    }, variant: desktops);

    testWidgets('that does not open says so, and where to get one', (
      tester,
    ) async {
      opens = false;
      await open(tester);
      await openSigner(tester);
      expect(find.text('No signer opened on this device.'), findsOneWidget);
      await tester.tap(find.text('Get Peridot'));
      expect(opened.last, 'https://github.com/nogringo/peridot#install');

      opens = true;
      await tester.tap(find.text('Open again'));
      await tester.pump();
      await tester.pump();
      final invitation = services.bunkers.invited.single;
      expect(opened.last, invitation.nostrConnectURL);
      expect(find.text('No signer opened on this device.'), findsNothing);

      await goBack(tester);
      expect(find.text('Log in'), findsOneWidget);
    }, variant: desktops);

    testWidgets(
      'is asked through NIP-55 on Android, and not on iOS',
      (tester) async {
        await open(tester);
        expect(find.text('Open my signer'), findsNothing);
        expect(find.text('Show a QR code'), findsOneWidget);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  });
}
