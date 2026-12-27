import 'dart:async';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';
import 'package:iolite/src/link_previews.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/signers/signer_codec.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

import 'local_chat.dart';
import 'local_only.dart';

const _factory = Bip340SignerFactory();

class _Services implements Services {
  @override
  final LinkPreviews? linkPreviews = null;

  @override
  final Profiles profiles = Profiles(NoProfile());

  @override
  final LocalSignerFactory signerFactory = _factory;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends Session {
  final ChatService _chat;

  _Session(Services services, this._chat) : super(services, _chat.identity) {
    chat = _chat;
    dataSigners = _chat.dataSigners;
  }

  @override
  DataKeyList get list => _chat.list;

  @override
  Future<void> reachDataKey(NostrSigner signer) async {
    await dataSigners!.add(signer);
    _chat.updateList(list);
  }
}

void main() {
  testWidgets('whoever logged in with their nsec alone pastes their backup to '
      'write', (tester) async {
    HttpOverrides.global = LocalOnly();
    FlutterSecureStorage.setMockInitialValues({});
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, closeChat) = (await tester.runAsync(() => openChat(relay)))!;
    // made on another device
    final dataKey = _factory.generateKeyPair();
    chat.updateList(
      DataKeyList(
        keys: [DataKey(pubkey: dataKey.publicKey, scope: kDmScope)],
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(
          session: _Session(_Services(), chat),
          links: NostrLinks(),
        ),
      ),
    );
    await tester.pump();
    final notice = find.text("You can't write from this device yet.");
    expect(notice, findsOneWidget);

    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle();
    final field = find.widgetWithText(TextField, 'Backup');
    expect(field, findsOneWidget);
    final l10n = lookupAppLocalizations(const Locale('en'));
    final identity = SignerCodec.privateKeyOf(chat.identity)!;
    await tester.enterText(
      field,
      '${l10n.backupIdentityLine(Nsec(identity).encode())}\n'
      '${l10n.backupDataKeyLine(Nsec(dataKey.privateKey).encode())}',
    );
    await tester.pump();
    await tester.tap(find.text('Use this key'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(chat.canWrite, isTrue);
    expect(notice, findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(closeChat().whenComplete(() => closed = true));
    for (var i = 0; i < 200 && !closed; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(closed, isTrue);
    await tester.runAsync(relay.stop);
    await letSocketsClose(tester);
  });
}
