import 'dart:async';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/backup.dart';
import 'package:iolite/src/browser_page.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';
import 'package:iolite/src/link_previews.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/profile_editor.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/signers/signer_codec.dart';
import 'package:iolite/src/ui/edit_profile_screen.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/login_screen.dart';
import 'package:iolite/src/ui/qr_code.dart';
import 'package:iolite/src/ui/settings_screen.dart';
import 'package:iolite/src/vanish.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_hidden_address.dart';
import 'fake_language.dart';
import 'local_chat.dart';
import 'local_only.dart';
import 'moody_signer.dart';

const _factory = Bip340SignerFactory();

class _Services implements Services {
  @override
  final signerFactory = _factory;
  @override
  final session = ValueNotifier<Session?>(null);
  @override
  final profiles = Profiles(NoProfile());
  @override
  final language = FakeLanguage();
  @override
  final hiddenAddress = FakeHiddenAddress();
  @override
  final links = NostrLinks();
  @override
  final LinkPreviews? linkPreviews = null;
  @override
  List<String> identities = const [];

  var created = 0;
  Exception? failure;
  (NostrSigner, List<NostrSigner>)? loggedIn;
  var loggedOut = false;
  var erased = false;

  @override
  Future<void> createIdentity() async {
    if (failure case final failure?) throw failure;
    created++;
  }

  @override
  Future<void> login(
    NostrSigner signer, {
    List<NostrSigner> dataKeys = const [],
  }) async => loggedIn = (signer, dataKeys);

  @override
  Future<void> logout() async => loggedOut = true;

  @override
  Future<void> eraseAccount() async => erased = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The profile of an identity that has none yet.
class _Editor implements ProfileEditor {
  @override
  final NostrSigner identity;
  @override
  final Profiles profiles;
  String? notRead;

  _Editor(this.identity, this.profiles);

  @override
  String get me => identity.publicKey;

  @override
  Future<Nip01Event?> read() async {
    if (notRead case final reason?) throw ProfileNotReadException(reason);
    return null;
  }

  @override
  Future<void> save({
    required Nip01Event? current,
    required String name,
    Uint8List? picture,
    bool removePicture = false,
  }) async => profiles.show(
    Nip01Event(
      pubkey: me,
      kind: 0,
      tags: const [],
      content: editedProfileContent(null, name: name),
    ),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Its keys are nowhere else: those of the identity when it was just made, or
/// its data key alone when the identity is in a signer or was brought.
class _NewSession extends Session {
  final ChatService _chat;

  @override
  var backupDue = true;

  final bool brought;

  @override
  bool get identityBackupDue => !brought && super.identityBackupDue;

  /// What becomes of the request to vanish.
  VanishResult? vanished;

  _NewSession(
    Services services,
    this._chat, {
    NostrSigner? account,
    this.brought = false,
  }) : super(services, account ?? _chat.identity) {
    chat = _chat;
    dataSigners = _chat.dataSigners;
  }

  @override
  DataKeyList get list => _chat.list;

  @override
  Future<List<VanishRequest>> signVanishRequests() async => [
    await signVanishRequest(account, [
      for (final name in ['one', 'two', 'three'])
        RelayUrl.parse('wss://$name.test'),
    ], everywhere: true),
  ];

  @override
  Future<VanishResult?> vanish(List<VanishRequest> requests) async => vanished;

  @override
  Future<void> backupSaved() async {
    backupDue = false;
    notifyListeners();
  }
}

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: home,
);

void _openIn(BrowserPage page) {
  final before = BrowserPage.current;
  BrowserPage.current = page;
  addTearDown(() => BrowserPage.current = before);
}

final _onIphone = TargetPlatformVariant.only(TargetPlatform.iOS);
final _onMac = TargetPlatformVariant.only(TargetPlatform.macOS);

void main() {
  late _Services services;
  String? copied;

  setUp(() {
    services = _Services();
    copied = null;
    FlutterSecureStorage.setMockInitialValues({});
  });

  void listenToClipboard(WidgetTester tester) => tester
      .binding
      .defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });

  group('the login screen', () {
    testWidgets('makes an account in one tap, with nothing to type', (
      tester,
    ) async {
      await tester.pumpWidget(_app(LoginScreen(services: services)));
      expect(find.byType(TextField), findsNothing);

      await tester.tap(find.text('Get started'));
      await tester.pumpAndSettle();
      expect(services.created, 1);
    });

    testWidgets('says why an account was not made, and tries again', (
      tester,
    ) async {
      services.failure = Exception('no room left');
      await tester.pumpWidget(_app(LoginScreen(services: services)));
      await tester.tap(find.text('Get started'));
      await tester.pumpAndSettle();
      expect(find.textContaining('no room left'), findsOneWidget);

      services.failure = null;
      await tester.tap(find.text('Get started'));
      await tester.pumpAndSettle();
      expect(services.created, 1);
      expect(find.textContaining('no room left'), findsNothing);
    });

    testWidgets('says who invites, by their name once it is read', (
      tester,
    ) async {
      final alice = _factory.generateKeyPair().publicKey;
      await tester.pumpWidget(_app(LoginScreen(services: services)));
      expect(find.textContaining('to talk on iolite'), findsNothing);

      services.links.value = Npub(alice).encode();
      await tester.pumpAndSettle();
      expect(find.text('You are invited to talk on iolite.'), findsOneWidget);

      services.profiles.show(
        Nip01Event(
          pubkey: alice,
          kind: 0,
          tags: const [],
          content: '{"name":"Alice"}',
        ),
      );
      await tester.pump();
      expect(find.text('Alice invites you to talk on iolite.'), findsOneWidget);

      await tester.tap(find.text('Get started'));
      await tester.pumpAndSettle();
      expect(services.created, 1);
      expect(services.links.value, isNotNull, reason: 'the messages open it');
    });

    group('offers the home screen', () {
      final offer = find.text('Add to the home screen');

      testWidgets('in a browser of an iPhone, and still makes an account in '
          'one tap', (tester) async {
        _openIn(const BrowserPage(isWebKit: true));
        await tester.pumpWidget(_app(LoginScreen(services: services)));
        await tester.tap(offer);
        await tester.pumpAndSettle();
        expect(find.textContaining('"Add to Home Screen"'), findsOneWidget);
        expect(find.textContaining('and start there'), findsOneWidget);
        expect(find.textContaining('paste the backup'), findsNothing);

        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Get started'));
        await tester.pumpAndSettle();
        expect(services.created, 1);
      }, variant: _onIphone);

      testWidgets('not where iolite is there already', (tester) async {
        _openIn(const BrowserPage(isWebKit: true, isInstalled: true));
        await tester.pumpWidget(_app(LoginScreen(services: services)));
        expect(offer, findsNothing);
      }, variant: _onIphone);

      testWidgets('not in the app', (tester) async {
        await tester.pumpWidget(_app(LoginScreen(services: services)));
        expect(offer, findsNothing);
      }, variant: _onIphone);

      testWidgets('not on a Mac', (tester) async {
        _openIn(const BrowserPage(isWebKit: true));
        await tester.pumpWidget(_app(LoginScreen(services: services)));
        expect(offer, findsNothing);
      }, variant: _onMac);

      testWidgets('in full on a small screen with large text', (tester) async {
        _openIn(const BrowserPage(isWebKit: true));
        // the font of the tests is twice as wide as the one of a phone
        tester.view.physicalSize = const Size(440, 568);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        tester.platformDispatcher
          ..localeTestValue = const Locale('de')
          ..localesTestValue = const [Locale('de')]
          ..textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        await tester.pumpWidget(_app(LoginScreen(services: services)));
        final button = find.text('Zum Home-Bildschirm hinzufügen');
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }, variant: _onIphone);
    });

    testWidgets('logs in a pasted backup with its data key', (tester) async {
      final [identity, data] = [
        _factory.generateKeyPair(),
        _factory.generateKeyPair(),
      ];
      await tester.pumpWidget(_app(LoginScreen(services: services)));
      await tester.tap(find.text('I already have an account'));
      await tester.pumpAndSettle();

      final l10n = lookupAppLocalizations(const Locale('en'));
      await tester.enterText(
        find.byType(TextField),
        '${l10n.backupIdentityLine(Nsec(identity.privateKey).encode())}\n'
        '${l10n.backupDataKeyLine(Nsec(data.privateKey).encode())}',
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Log in'));
      await tester.pumpAndSettle();

      final (signer, dataKeys) = services.loggedIn!;
      expect(signer.publicKey, identity.publicKey);
      expect(dataKeys.single.publicKey, data.publicKey);
      expect(find.byType(LoginScreen), findsOneWidget);
    });
  });

  group('a new account', () {
    late MockRelay relay;
    late ChatService chat;
    late Future<void> Function() closeChat;
    late _NewSession session;
    late _Editor editor;
    late NostrLinks links;

    Future<void> open(
      WidgetTester tester, {
      bool inSigner = false,
      bool brought = false,
      Size size = const Size(390, 844),
      String? profileNotRead,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      listenToClipboard(tester);
      // the relay is on this machine: a widget test refuses every connection
      HttpOverrides.global = LocalOnly();
      relay = MockRelay();
      await tester.runAsync(relay.start);
      (chat, closeChat) = (await tester.runAsync(() => openChat(relay)))!;
      session = _NewSession(
        services,
        chat,
        account: inSigner ? MoodySigner(chat.identity) : null,
        brought: brought,
      );
      editor = _Editor(chat.identity, services.profiles)
        ..notRead = profileNotRead;
      session.profile = editor;
      links = NostrLinks();
      await tester.pumpWidget(
        _app(
          ListenableBuilder(
            listenable: session,
            builder: (_, _) => HomeScreen(session: session, links: links),
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> close(WidgetTester tester) async {
      var closed = false;
      unawaited(
        closeChat().then((_) => relay.stop()).whenComplete(() => closed = true),
      );
      for (var i = 0; i < 100 && !closed; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(closed, isTrue);
    }

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('has its address at hand', (tester) async {
      await open(tester);
      expect(find.textContaining('only on this device'), findsNothing);

      await tester.tap(find.text('Copy your address'));
      await tester.pump();
      expect(copied, invitationOf(chat.me));
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('has its QR code next to the list where there is room', (
      tester,
    ) async {
      await open(tester, size: const Size(1200, 700));
      expect(find.text('No conversations yet.'), findsOneWidget);
      expect(find.text('Pick a conversation.'), findsNothing);
      expect(find.byType(QrCodeView), findsOneWidget);

      await tester.tap(find.text('Copy your address'));
      await tester.pump();
      expect(copied, invitationOf(chat.me));
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('is offered a name until it has one', (tester) async {
      await open(tester, size: const Size(1200, 700));
      await settle(tester);
      final qrCode = tester.getTopLeft(find.byType(QrCodeView));
      final offer = find.text('Add your name');
      expect(tester.getBottomLeft(offer).dy, lessThan(qrCode.dy));

      await tester.tap(offer);
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'Alice');
      await tester.pump();
      await tester.tap(find.text('Save'));
      await settle(tester);
      expect(find.byType(EditProfileScreen), findsNothing);
      expect(find.byType(QrCodeView), findsOneWidget);
      expect(offer, findsNothing);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    group('that an invitation takes to a conversation', () {
      final nameless = find.text('Others see you without a name.');

      Future<void> follow(WidgetTester tester) async {
        links.value = Npub(_factory.generateKeyPair().publicKey).encode();
        // what this device holds is read outside of the time of the test
        await tester.runAsync(() => chat.opened);
        await settle(tester);
        await settle(tester);
        expect(find.widgetWithText(TextField, 'Message'), findsOneWidget);
      }

      for (final size in const [Size(320, 568), Size(1200, 700)]) {
        testWidgets('is offered a name there, on $size', (tester) async {
          await open(tester, size: size);
          await follow(tester);
          expect(nameless, findsOneWidget);

          await tester.tap(find.text('Add your name'));
          await settle(tester);
          await tester.enterText(find.byType(TextField), 'Zoe');
          await tester.pump();
          await tester.tap(find.text('Save'));
          await settle(tester);
          expect(find.widgetWithText(TextField, 'Message'), findsOneWidget);
          expect(nameless, findsNothing);
          expect(tester.takeException(), isNull);
          await close(tester);
        });
      }

      testWidgets('reads in full with a long label and large text', (
        tester,
      ) async {
        tester.platformDispatcher
          ..localeTestValue = const Locale('de')
          ..localesTestValue = const [Locale('de')]
          ..textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        await open(tester);
        links.value = Npub(_factory.generateKeyPair().publicKey).encode();
        await tester.runAsync(() => chat.opened);
        await settle(tester);
        await settle(tester);
        expect(find.text('Deinen Namen hinzufügen'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await close(tester);
      });

      testWidgets('may go without one', (tester) async {
        await open(tester);
        await follow(tester);
        await tester.tap(find.byTooltip('Dismiss'));
        await settle(tester);
        expect(nameless, findsNothing);

        await tester.tap(find.byType(BackButton));
        await settle(tester);
        await follow(tester);
        expect(nameless, findsNothing);
        await close(tester);
      });

      testWidgets('is offered none in the notes to oneself', (tester) async {
        await open(tester);
        await tester.tap(find.text('Notes to yourself'));
        await settle(tester);
        await settle(tester);
        expect(find.widgetWithText(TextField, 'Message'), findsOneWidget);
        expect(nameless, findsNothing);
        await close(tester);
      });
    });

    testWidgets('is offered no name when its profile was not read', (
      tester,
    ) async {
      await open(tester, profileNotRead: 'no relay');
      await settle(tester);
      expect(find.text('Copy your address'), findsOneWidget);
      expect(find.text('Add your name'), findsNothing);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('has its profile and its address in the menu', (tester) async {
      await open(tester);
      services.identities = [chat.me];
      final account = find.byTooltip('Account');
      await tester.tap(account);
      await settle(tester);
      await tester.tap(find.text(shortNpub(chat.me)));
      await settle(tester);
      expect(find.byType(EditProfileScreen), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await settle(tester);

      await tester.tap(account);
      await settle(tester);
      expect(find.text('Delete account'), findsNothing);
      await tester.tap(find.text('Your address'));
      await settle(tester);
      expect(find.byType(QrCodeView), findsOneWidget);
      expect(find.text(invitationOf(chat.me)), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('finds its backup in the menu until it is saved', (
      tester,
    ) async {
      await open(tester);
      final account = find.byTooltip('Account');
      final dot = find.bySemanticsLabel('Back up account');
      expect(dot, findsOneWidget);
      await tester.tap(account);
      await settle(tester);
      expect(
        tester.getTopLeft(find.text('Add an account')).dy,
        greaterThan(tester.getBottomLeft(account).dy),
      );
      await tester.tap(find.text('Back up account'));
      await settle(tester);
      await tester.tap(find.text('I saved it'));
      await settle(tester);
      expect(dot, findsNothing);

      await tester.tap(account);
      await settle(tester);
      expect(find.text('Back up account'), findsNothing);
      await tester.tap(find.text('Settings'));
      await settle(tester);
      // it can be made again from there
      expect(find.text('Back up account'), findsOneWidget);
      expect(find.text('Backed up'), findsOneWidget);
      expect(find.text('Language'), findsOneWidget);
      // nothing wakes iolite here
      expect(find.text('Notifications'), findsNothing);

      await tester.tap(find.text('Blocked accounts'));
      await settle(tester);
      await settle(tester);
      expect(find.text('Blocked accounts'), findsOneWidget);
      expect(find.text('Language'), findsNothing);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    group('in a browser that may erase it', () {
      final warning = find.textContaining('This browser may erase the account');

      testWidgets('is told at once, and shown how to move', (tester) async {
        _openIn(const BrowserPage(isWebKit: true));
        await open(tester);
        expect(warning, findsOneWidget);

        await tester.tap(find.text('Back up'));
        await settle(tester);
        expect(find.textContaining('which may erase them'), findsOneWidget);
        // the way there starts with the backup
        expect(find.text('Add to the home screen'), findsNothing);
        await tester.tap(find.text('Copy the backup'));
        await settle(tester);
        await tester.ensureVisible(find.text('Add to the home screen'));
        await tester.tap(find.text('Add to the home screen'));
        await settle(tester);
        expect(find.textContaining('paste the backup'), findsOneWidget);
        await tester.tap(find.text('Close'));
        await settle(tester);

        await tester.tap(find.text('I saved it'));
        await settle(tester);
        expect(warning, findsNothing);
        expect(tester.takeException(), isNull);
        await close(tester);
      }, variant: _onIphone);

      testWidgets('is told on a Mac too, which has no home screen', (
        tester,
      ) async {
        _openIn(const BrowserPage(isWebKit: true));
        await open(tester);
        await tester.tap(find.text('Back up'));
        await settle(tester);
        await tester.tap(find.text('Copy the backup'));
        await settle(tester);
        expect(find.text('I saved it'), findsOneWidget);
        expect(find.text('Add to the home screen'), findsNothing);
        await close(tester);
      }, variant: _onMac);

      testWidgets('is told nothing once iolite is on the home screen', (
        tester,
      ) async {
        _openIn(const BrowserPage(isWebKit: true, isInstalled: true));
        await open(tester);
        expect(warning, findsNothing);
        await close(tester);
      }, variant: _onIphone);

      testWidgets('is told nothing for an identity that is elsewhere', (
        tester,
      ) async {
        _openIn(const BrowserPage(isWebKit: true));
        await open(tester, brought: true);
        expect(warning, findsNothing);
        await close(tester);
      }, variant: _onIphone);

      testWidgets('is told in the conversation of an invitation, after the '
          'name', (tester) async {
        _openIn(const BrowserPage(isWebKit: true));
        await open(tester, size: const Size(320, 568));
        links.value = Npub(_factory.generateKeyPair().publicKey).encode();
        await tester.runAsync(() => chat.opened);
        await settle(tester);
        await settle(tester);
        expect(find.text('Others see you without a name.'), findsOneWidget);
        expect(warning, findsNothing);

        await tester.tap(find.byTooltip('Dismiss'));
        await settle(tester);
        expect(find.text('Others see you without a name.'), findsNothing);
        expect(warning, findsOneWidget);
        await tester.tap(find.text('Back up'));
        await settle(tester);
        expect(find.text('Copy the backup'), findsOneWidget);
        await tester.tap(find.text('Later'));
        await settle(tester);

        await tester.tap(find.byTooltip('Dismiss'));
        await settle(tester);
        expect(warning, findsNothing);
        expect(tester.takeException(), isNull);
        await close(tester);
      }, variant: _onIphone);
    });

    testWidgets('is asked for a backup once it has a message', (tester) async {
      await open(tester);
      await tester.runAsync(() async {
        final shown = Completer<void>();
        chat.addListener(() {
          if (chat.conversations.isNotEmpty && !shown.isCompleted) {
            shown.complete();
          }
        });
        await chat.send({chat.me}, 'hello');
        await shown.future;
      });
      await settle(tester);
      expect(find.textContaining('only on this device'), findsOneWidget);

      await tester.tap(find.text('Back up'));
      await settle(tester);
      await tester.tap(find.text('Copy the backup'));
      await tester.pump();
      expect(privateKeysIn(copied!), [
        SignerCodec.privateKeyOf(chat.identity),
        SignerCodec.privateKeyOf(chat.writableKeys.single),
      ]);

      await tester.tap(find.text('I saved it'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.textContaining('only on this device'), findsNothing);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('whose identity is in a signer backs up its data key alone, '
        'and logs out freely', (tester) async {
      await open(tester, inSigner: true);
      await tester.runAsync(() async {
        final shown = Completer<void>();
        chat.addListener(() {
          if (chat.conversations.isNotEmpty && !shown.isCompleted) {
            shown.complete();
          }
        });
        await chat.send({chat.me}, 'hello');
        await shown.future;
      });
      await settle(tester);
      expect(
        find.textContaining('opens your messages is only on this device'),
        findsOne,
      );

      await tester.tap(find.text('Back up'));
      await settle(tester);
      expect(find.text('Back up messages'), findsOneWidget);
      await tester.tap(find.text('Copy the backup'));
      await tester.pump();
      expect(privateKeysIn(copied!), [
        SignerCodec.privateKeyOf(chat.writableKeys.single),
      ]);
      await tester.tap(find.text('Later'));
      await settle(tester);

      await tester.tap(find.byTooltip('Account'));
      await settle(tester);
      await tester.tap(find.text('Log out'));
      await settle(tester);
      expect(find.text('This account is not backed up'), findsNothing);
      expect(services.loggedOut, isTrue);
      await close(tester);
    });

    testWidgets('whose nsec was pasted is told what that key does not bring '
        'back, and logs out freely', (tester) async {
      await open(tester, brought: true);
      await tester.runAsync(() async {
        final shown = Completer<void>();
        chat.addListener(() {
          if (chat.conversations.isNotEmpty && !shown.isCompleted) {
            shown.complete();
          }
        });
        await chat.send({chat.me}, 'hello');
        await shown.future;
      });
      await settle(tester);
      expect(find.textContaining('only on this device'), findsNothing);
      expect(find.textContaining('Your Nostr key alone'), findsOneWidget);

      await tester.tap(find.text('Back up'));
      await settle(tester);
      expect(find.textContaining('nobody can give you'), findsNothing);
      await tester.tap(find.text('Copy the backup'));
      await tester.pump();
      expect(privateKeysIn(copied!), [
        SignerCodec.privateKeyOf(chat.identity),
        SignerCodec.privateKeyOf(chat.writableKeys.single),
      ]);
      await tester.tap(find.text('Later'));
      await settle(tester);

      await tester.tap(find.byTooltip('Account'));
      await settle(tester);
      await tester.tap(find.text('Log out'));
      await settle(tester);
      expect(find.text('This account is not backed up'), findsNothing);
      expect(services.loggedOut, isTrue);
      await close(tester);
    });

    testWidgets('is not logged out by accident before its backup', (
      tester,
    ) async {
      await open(tester);
      Future<void> logOut() async {
        await tester.tap(find.byTooltip('Account'));
        await settle(tester);
        await tester.tap(find.text('Log out'));
        await settle(tester);
      }

      await logOut();
      expect(find.text('This account is not backed up'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(services.loggedOut, isFalse);

      await session.backupSaved();
      await logOut();
      expect(services.loggedOut, isTrue);
      await close(tester);
    });

    testWidgets('is deleted from the device, or everywhere', (tester) async {
      await open(tester);
      Future<void> openDialog() async {
        await tester.tap(find.byTooltip('Account'));
        await settle(tester);
        await tester.tap(find.text('Settings'));
        await settle(tester);
        await tester.tap(find.text('Delete account'));
        await settle(tester);
      }

      // what plays leaves files, which are deleted for real
      Future<void> pumpUntil(bool Function() done) async {
        for (var i = 0; i < 100 && !done(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await settle(tester);
        }
      }

      final delete = find.widgetWithText(FilledButton, 'Delete');
      bool canDelete() => tester.widget<FilledButton>(delete).enabled;

      await openDialog();
      expect(
        find.textContaining('This account is not backed up'),
        findsOneWidget,
      );
      expect(canDelete(), isTrue);

      await tester.tap(find.text('Everywhere'));
      await settle(tester);
      expect(canDelete(), isFalse);
      final understood = find.text('I understand that nobody can undo this');
      await tester.ensureVisible(understood);
      await settle(tester);
      await tester.tap(understood);
      await settle(tester);
      await tester.tap(delete);
      await settle(tester);
      expect(
        find.textContaining('could not be deleted everywhere'),
        findsOneWidget,
      );
      expect(services.erased, isFalse);

      session.vanished = (asked: 4, erased: 1, partial: 2, silent: 1);
      await tester.tap(delete);
      await pumpUntil(() => delete.evaluate().isEmpty);
      expect(services.erased, isTrue);
      expect(find.textContaining('may remain online'), findsOneWidget);
      expect(find.textContaining('1 relay erases'), findsNothing);
      await tester.tap(find.text('Details'));
      await settle(tester);
      expect(
        find.text(
          '1 relay erases everything, out of the 4 that were asked. '
          '2 relays only delete what iolite knows of: the profile, the lists '
          'and the messages received. '
          'iolite asks again those that did not answer.',
        ),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      // it is one of the account that is gone
      expect(find.byType(SettingsScreen), findsNothing);

      services.erased = false;
      await openDialog();
      await tester.tap(delete);
      await pumpUntil(() => delete.evaluate().isEmpty);
      expect(services.erased, isTrue);
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(SettingsScreen), findsNothing);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  });
}
