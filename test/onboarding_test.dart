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
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/signers/signer_codec.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/login_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'local_chat.dart';
import 'local_only.dart';

const _factory = Bip340SignerFactory();

class _Services implements Services {
  @override
  final signerFactory = _factory;
  @override
  final session = ValueNotifier<Session?>(null);
  @override
  final profiles = Profiles(NoProfile());
  @override
  final identities = const [];

  var created = 0;
  Exception? failure;
  (NostrSigner, List<NostrSigner>)? loggedIn;
  var loggedOut = false;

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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Its identity was just made, and its keys are nowhere else.
class _NewSession extends Session {
  final ChatService _chat;

  @override
  var backupDue = true;

  _NewSession(Services services, this._chat) : super(services, _chat.identity) {
    chat = _chat;
    dataSigners = _chat.dataSigners;
  }

  @override
  DataKeyList get list => _chat.list;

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

    testWidgets('logs in a pasted backup with its data key', (tester) async {
      final [identity, data] = [
        _factory.generateKeyPair(),
        _factory.generateKeyPair(),
      ];
      await tester.pumpWidget(_app(LoginScreen(services: services)));
      await tester.tap(find.text('I already have a Nostr key'));
      await tester.pumpAndSettle();
      final paste = find.text('Paste an nsec or a backup');
      await tester.ensureVisible(paste);
      await tester.tap(paste);
      await tester.pumpAndSettle();

      final l10n = lookupAppLocalizations(const Locale('en'));
      await tester.enterText(
        find.byType(TextField),
        '${l10n.backupIdentityLine(Nsec(identity.privateKey).encode())}\n'
        '${l10n.backupDataKeyLine(Nsec(data.privateKey).encode())}',
      );
      await tester.tap(find.text('Use this key'));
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

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      listenToClipboard(tester);
      // the relay is on this machine: a widget test refuses every connection
      HttpOverrides.global = LocalOnly();
      relay = MockRelay();
      await tester.runAsync(relay.start);
      (chat, closeChat) = (await tester.runAsync(() => openChat(relay)))!;
      session = _NewSession(services, chat);
      await tester.pumpWidget(
        _app(
          ListenableBuilder(
            listenable: session,
            builder: (_, _) => HomeScreen(session: session),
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
      expect(copied, Npub(chat.me).encode());
      expect(tester.takeException(), isNull);
      await close(tester);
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
  });
}
