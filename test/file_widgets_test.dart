import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/chat_store.dart';
import 'package:iolite/src/chat/file_transfer.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/chat/wrap_keys.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';
import 'package:iolite/src/data_keys/data_signers.dart';
import 'package:iolite/src/media_metadata.dart';
import 'package:iolite/src/signers/signer_codec.dart';
import 'package:iolite/src/storage/local_file.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';
import 'package:iolite/src/ui/file_widgets.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/pasted_files.dart' show canCopyImages;
import 'package:material_ui/material_ui.dart';

import 'fake_blossom.dart';
import 'local_files.dart';

const _factory = Bip340SignerFactory();
const _server = 'https://one.blossom.test';
final _png = base64.decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA'
  '60e6kgAAAABJRU5ErkJggg==',
);

/// A chat that never talks to a relay: enough to open files.
ChatService _chat(FakeBlossom blossom) {
  final identity = _factory.createWithNewKeyPair();
  final relayManager = RelayManager(
    nostrTransportFactory: webSocketTransportFactory(),
  );
  final reqs = RelayReqs(
    relayManager: relayManager,
    eventVerifier: Bip340EventVerifier(),
  );
  final nip65 = Nip65Fetcher(reqs: reqs, relays: const []);
  final dmRelays = DmRelaysFetcher(
    reqs: reqs,
    nip65Fetcher: nip65,
    relays: const [],
  );
  final blossomServers = BlossomServersFetcher(
    reqs: reqs,
    nip65Fetcher: nip65,
    relays: const [],
  );
  final queue = PublishQueue.withDostr(
    relayManager,
    store: MemoryPublishQueueStore(),
    relayListFn: fetcherUrlListFn(
      nip65: nip65,
      dmRelays: dmRelays,
      blossomServers: blossomServers,
    ),
  );
  return ChatService(
    identity: identity,
    dataSigners: DataSigners(
      storage: const FlutterSecureStorage(),
      identityPubkey: identity.publicKey,
      codec: SignerCodec(
        relayReqs: reqs,
        relayPublishes: RelayPublishes(relayManager: relayManager),
        signerFactory: _factory,
        bunkerAuthCallback: (_) {},
      ),
      cache: MemoryDecryptionCache(),
    ),
    giftWrap: GiftWrap(
      signer: () => identity,
      eventVerifier: Bip340EventVerifier(),
      signerFactory: _factory,
    ),
    relayManager: relayManager,
    reqs: reqs,
    publishes: RelayPublishes(relayManager: relayManager),
    signerFactory: _factory,
    queue: queue,
    wrapKeys: WrapKeys(
      store: SqliteLocalStore.inMemory(),
      queue: queue,
      relayManager: relayManager,
      signerFactory: _factory,
    ),
    dmRelaysFetcher: dmRelays,
    blossom: Blossom(httpClient: blossom.client),
    blossomServers: blossomServers,
    store: ChatStore(SqliteLocalStore.inMemory()),
    list: const DataKeyList(),
  );
}

void main() {
  late FakeBlossom blossom;
  late ChatService chat;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    blossom = FakeBlossom([_server]);
    chat = _chat(blossom);
  });

  /// A message that sends [bytes], encrypted on the server.
  Future<ChatMessage> fileMessage(
    WidgetTester tester,
    Uint8List bytes,
    String mimeType,
  ) async {
    final key = Uint8List.fromList(List.generate(32, (i) => i));
    final nonce = Uint8List(12);
    final encrypted = referenceAesGcm(
      encrypt: true,
      data: bytes,
      key: key,
      nonce: nonce,
    );
    final hash = '${sha256.convert(encrypted)}';
    blossom.blobs[_server]![hash] = encrypted;
    final file = ChatFile(
      url: '$_server/$hash',
      mimeType: mimeType,
      key: key,
      nonce: nonce,
      sha256: hash,
      size: encrypted.length,
    );
    return ChatMessage.fromRumor(
      Nip01Event(
        pubkey: _factory.createWithNewKeyPair().publicKey,
        kind: kFileMessageKind,
        tags: [
          ['p', chat.me],
          ...file.toTags(),
        ],
        content: file.url,
      ),
    );
  }

  Future<void> pump(
    WidgetTester tester,
    ChatMessage message, {
    required bool loadsImage,
    Locale locale = const Locale('en'),
  }) => tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: FileContent(
          chat: chat,
          message: message,
          foreground: Colors.black,
          loadsImage: loadsImage,
        ),
      ),
    ),
  );

  /// Lets the download and the isolate that decrypts finish.
  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  testWidgets('an image from a stranger waits to be asked for', (tester) async {
    final message = await fileMessage(tester, _png, 'image/png');
    await pump(tester, message, loadsImage: false);
    await tester.pump();

    expect(find.text('Show the image'), findsOneWidget);
    expect(blossom.requests, isEmpty);

    await tester.tap(find.text('Show the image'));
    await settle(tester, () => find.byType(Image).evaluate().isNotEmpty);
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('Show the image'), findsNothing);
    expect(blossom.requests, ['GET ${message.file!.url}']);
  });

  testWidgets('an image of a conversation the user wrote in loads', (
    tester,
  ) async {
    final message = await fileMessage(tester, _png, 'image/png');
    await pump(tester, message, loadsImage: true);
    await settle(tester, () => find.byType(Image).evaluate().isNotEmpty);

    expect(find.byType(Image), findsOneWidget);
    expect(find.bySemanticsLabel('Image, Open the image'), findsOneWidget);
  });

  testWidgets('an opened image is copied to the clipboard as a PNG', (
    tester,
  ) async {
    final copied = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('pasteboard'),
      (call) async {
        if (call.method == 'writeImage') copied.add(call.arguments);
        return null;
      },
    );
    final message = await fileMessage(tester, _png, 'image/png');
    await pump(tester, message, loadsImage: true);
    // decoded, or it has no size to tap
    await settle(
      tester,
      () =>
          find.byType(Image).evaluate().isNotEmpty &&
          !tester.getSize(find.byType(Image)).isEmpty,
    );

    await tester.tap(find.byType(Image));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Save'), findsOneWidget);
    await tester.tap(find.byTooltip('Copy the image'));
    await settle(tester, () => copied.isNotEmpty);
    await tester.pumpAndSettle();
    expect(copied, [_png]);
    expect(find.byTooltip('Copied'), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    expect(find.byTooltip('Copy the image'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Copy the image'), findsNothing);
  }, skip: !canCopyImages);

  testWidgets('a right click on an image offers to copy it', (tester) async {
    final copied = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('pasteboard'),
      (call) async {
        if (call.method == 'writeImage') copied.add(call.arguments);
        return null;
      },
    );
    final message = await fileMessage(tester, _png, 'image/png');
    await pump(tester, message, loadsImage: true);
    await settle(
      tester,
      () =>
          find.byType(Image).evaluate().isNotEmpty &&
          !tester.getSize(find.byType(Image)).isEmpty,
    );

    await tester.tap(find.byType(Image), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Save'), findsOneWidget);
    expect(find.byTooltip('Close'), findsNothing);

    await tester.tap(find.text('Copy the image'));
    await settle(tester, () => copied.isNotEmpty);
    await tester.pumpAndSettle();
    expect(copied, [_png]);
    expect(find.text('Copy the image'), findsNothing);
    expect(find.text('The image could not be copied.'), findsNothing);
  }, skip: !canCopyImages);

  testWidgets('a PDF says what it is and waits to be saved', (tester) async {
    final message = await fileMessage(
      tester,
      Uint8List(2400),
      'application/pdf',
    );
    await pump(tester, message, loadsImage: true, locale: const Locale('fr'));
    await tester.pump();

    expect(find.text('PDF'), findsOneWidget);
    expect(find.text('2 ko'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Enregistrer')), findsOneWidget);
    expect(blossom.requests, isEmpty);
  });

  testWidgets('an image its servers lost says so and can be asked again', (
    tester,
  ) async {
    final message = await fileMessage(tester, _png, 'image/png');
    final lost = blossom.blobs[_server]!.remove(message.file!.sha256)!;
    await pump(tester, message, loadsImage: true);
    await settle(tester, () => find.text('Try again').evaluate().isNotEmpty);

    expect(find.text('This file is no longer on its servers.'), findsOneWidget);

    blossom.blobs[_server]![message.file!.sha256!] = lost;
    await tester.tap(find.text('Try again'));
    await settle(tester, () => find.byType(Image).evaluate().isNotEmpty);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('a file that waits to be sent shows its name and size', (
    tester,
  ) async {
    var removed = false;
    final file = (await tester.runAsync(
      () => LocalFile.of(Uint8List(1200000)),
    ))!;
    Future<void> show({FileTransfer? transfer}) => tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: AttachmentBar(
            attachment: Attachment(
              name: 'contract.pdf',
              file: file,
              mimeType: 'application/pdf',
            ),
            transfer: transfer,
            onRemove: () => removed = true,
          ),
        ),
      ),
    );

    await show();
    expect(find.text('contract.pdf'), findsOneWidget);
    expect(find.text('1.2 MB'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove the file'));
    expect(removed, isTrue);

    final transfer = FileTransfer();
    await show(transfer: transfer);
    expect(find.byTooltip('Remove the file'), findsNothing);
    expect(find.bySemanticsLabel('Sending the file'), findsOneWidget);
    double? shown() => tester
        .widget<CircularProgressIndicator>(
          find.byType(CircularProgressIndicator),
        )
        .value;
    expect(shown(), isNull);
    transfer.moved(300000, 1200000);
    await tester.pump();
    expect(shown(), 0.25);
    await tester.tap(find.byTooltip('Stop'));
    expect(transfer.isStopped, isTrue);
  });

  testWidgets('a photo and a film lose the place they were taken at', (
    tester,
  ) async {
    for (final (name, mimeType) in [
      ('photo.jpg', 'image/jpeg'),
      ('photo.png', 'image/png'),
      ('film.mp4', 'video/mp4'),
    ]) {
      final bytes = File('test/fixtures/$name').readAsBytesSync();
      final (attachment, sent) = (await tester.runAsync(() async {
        final attachment = await attachmentOf(name, await LocalFile.of(bytes));
        return (attachment, await attachment.file.read());
      }))!;
      expect(attachment.mimeType, mimeType);
      expect(attachment.keepsMetadata, isFalse);
      if (mimeType.startsWith('image/')) {
        expect(sent, withoutMetadata(bytes, mimeType));
      }
      expect(latin1.decode(sent), isNot(contains('Canon')));
      expect(sent, isNot(bytes));
    }
  });

  testWidgets('a film that cannot be cleaned says so', (tester) async {
    final attachment = (await tester.runAsync(
      () async => attachmentOf('film.avi', await LocalFile.of(Uint8List(100))),
    ))!;
    expect(attachment.keepsMetadata, isTrue);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: AttachmentBar(
            attachment: attachment,
            transfer: null,
            onRemove: () {},
          ),
        ),
      ),
    );
    expect(
      find.text('iolite could not remove where and when it was taken.'),
      findsOneWidget,
    );
  });

  test('a sound in an MP4 stays a sound', () async {
    final bytes = File('test/fixtures/film.mp4').readAsBytesSync();
    final sound = await attachmentOf('voice.m4a', await LocalFile.of(bytes));
    expect(sound.mimeType, 'audio/mp4');
  });

  testWidgets('a sound and a film wait for the user to play them', (
    tester,
  ) async {
    for (final (mimeType, label) in [
      ('audio/mp4', 'Audio'),
      ('video/mp4', 'Video'),
    ]) {
      final message = await fileMessage(tester, Uint8List(3000), mimeType);
      blossom.requests.clear();
      await pump(tester, message, loadsImage: true);
      await tester.pump();
      expect(find.text(label), findsOneWidget);
      expect(find.text('3 kB'), findsOneWidget);
      expect(find.byTooltip('Save'), findsOneWidget);
      expect(find.byTooltip('Play'), findsOneWidget);
      expect(blossom.requests, isEmpty);
    }
  });
}
