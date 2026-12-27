import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip05/dostr_nip05.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zxing/scanner.dart' show BarcodeScanner;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/browser_page.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/link_previews.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/people_search.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import 'local_chat.dart';

class _Names implements MetadataFetcher {
  final Map<String, String> names;

  /// Whom the relays of their own were asked about.
  final fetched = <String>{};

  /// What [watch] waits for before it answers.
  Future<void>? watchAfter;

  _Names(this.names);

  Nip01Event? _profileOf(String pubkey) => switch (names[pubkey]) {
    final name? => Nip01Event(
      pubkey: pubkey,
      kind: 0,
      tags: const [],
      content: jsonEncode({'name': name}),
    ),
    null => null,
  };

  @override
  Future<Nip01Event?> fetch(String pubkey, {bool forceRefresh = false}) async {
    fetched.add(pubkey);
    return _profileOf(pubkey);
  }

  @override
  Stream<Nip01Event> watch(String pubkey) async* {
    if (watchAfter case final wait?) await wait;
    if (_profileOf(pubkey) case final profile?) yield profile;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Search implements PeopleSearch {
  final asked = <String>[];

  /// What it gives for each name. A null answer is a relay that is silent.
  Future<List<FoundPerson>?> Function(String name) answer = (_) async =>
      const [];

  @override
  Future<List<FoundPerson>?> find(String name) {
    asked.add(name);
    return answer(name);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Services implements Services {
  @override
  final LinkPreviews? linkPreviews = null;

  @override
  final Profiles profiles;

  @override
  final Nip05Resolver nip05;

  @override
  final PeopleSearch peopleSearch;

  _Services(this.nip05, this.profiles, this.peopleSearch);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Films the codes the test shows it.
class _Camera extends CameraPlatform {
  final _started = StreamController<CameraInitializedEvent>.broadcast();
  final _frames = StreamController<CameraImageData>.broadcast();
  final _errors = StreamController<CameraErrorEvent>.broadcast();
  var isRefused = false;

  void see(String code) {
    final qr = QrImage(
      QrCode(
        payload: QrPayload.fromString(code),
        errorCorrectLevel: QrErrorCorrectLevel.low,
      ),
    );
    const dot = 6, margin = 4;
    final side = (qr.moduleCount + 2 * margin) * dot;
    final luminance = Uint8List(side * side)..fillRange(0, side * side, 255);
    for (var y = 0; y < qr.moduleCount * dot; y++) {
      for (var x = 0; x < qr.moduleCount * dot; x++) {
        if (qr.isDark(y ~/ dot, x ~/ dot)) {
          luminance[(y + margin * dot) * side + x + margin * dot] = 0;
        }
      }
    }
    _frames.add(
      CameraImageData(
        format: const CameraImageFormat(ImageFormatGroup.yuv420, raw: 35),
        planes: [CameraImagePlane(bytes: luminance, bytesPerRow: side)],
        width: side,
        height: side,
      ),
    );
  }

  @override
  Future<List<CameraDescription>> availableCameras() async => const [
    CameraDescription(
      name: 'back',
      lensDirection: CameraLensDirection.back,
      sensorOrientation: 90,
    ),
  ];

  @override
  Future<int> createCameraWithSettings(
    CameraDescription cameraDescription,
    MediaSettings mediaSettings,
  ) async =>
      isRefused ? throw CameraException('CameraAccessDenied', 'refused') : 1;

  @override
  Future<void> initializeCamera(
    int cameraId, {
    ImageFormatGroup imageFormatGroup = ImageFormatGroup.unknown,
  }) async => _started.add(
    CameraInitializedEvent(
      cameraId,
      640,
      480,
      ExposureMode.auto,
      true,
      FocusMode.auto,
      true,
    ),
  );

  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int cameraId) =>
      _started.stream;

  @override
  Stream<CameraErrorEvent> onCameraError(int cameraId) => _errors.stream;

  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() =>
      const Stream.empty();

  @override
  bool supportsImageStreaming() => true;

  @override
  Stream<CameraImageData> onStreamedFrameAvailable(
    int cameraId, {
    CameraImageStreamOptions? options,
  }) => _frames.stream;

  @override
  Future<double> getMinZoomLevel(int cameraId) async => 1;

  @override
  Future<double> getMaxZoomLevel(int cameraId) async => 1;

  @override
  Widget buildPreview(int cameraId) => const SizedBox();

  @override
  Future<void> dispose(int cameraId) async {}
}

void main() {
  String newPubkey() =>
      const Bip340SignerFactory().createWithNewKeyPair().publicKey;
  final bob = newPubkey();
  final carol = newPubkey();
  final dave = newPubkey();

  late MockRelay relay;
  late ChatService chat;
  late Future<void> Function() close;
  late Future<http.Response> Function(Uri url) answer;
  late List<Uri> asked;
  late NostrLinks links;
  late _Search search;
  late _Names names;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    asked = [];
    names = _Names({bob: 'Bob', carol: 'Carole Été', dave: 'Dave'});
    links = NostrLinks();
    search = _Search();
    answer = (_) async => http.Response(
      jsonEncode({
        'names': {'bob': bob},
      }),
      200,
    );
  });

  /// Opens the dialog of a user who already wrote to each of [wroteTo], and to
  /// themselves.
  Future<void> openDialog(
    WidgetTester tester, {
    List<Set<String>> wroteTo = const [],
    Set<String> blocked = const {},
    Set<String> follows = const {},
    Map<String, String> named = const {},
    Size size = const Size(1000, 700),
  }) async {
    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    relay = MockRelay();
    await tester.runAsync(relay.start);
    (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    await tester.runAsync(() async {
      await chat.store.putFollows(follows);
      await chat.openQuietly();
      for (final others in [
        if (wroteTo.isNotEmpty) {chat.me},
        ...wroteTo,
      ]) {
        await chat.send(others, 'Hello');
      }
    });
    for (final pubkey in blocked) {
      chat.setBlocked(pubkey, true);
    }
    named.forEach((pubkey, name) => chat.describe(pubkey, name: name));
    final profiles = Profiles(names);
    final nip05 = Nip05Resolver(
      httpClient: MockClient((request) {
        asked.add(request.url);
        return answer(request.url);
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(
          session: Session(_Services(nip05, profiles, search), chat.identity)
            ..chat = chat,
          links: links,
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('New conversation'));
    await tester.pumpAndSettle();
  }

  final field = find.descendant(
    of: find.byType(Dialog),
    matching: find.byType(TextField),
  );

  Future<void> type(WidgetTester tester, String typed) async {
    await tester.enterText(field, typed);
    await tester.pump();
    await tester.pump();
  }

  Future<void> searched(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
  }

  Future<void> enter(WidgetTester tester) async {
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> start(WidgetTester tester, String typed) async {
    await type(tester, typed);
    await tester.tap(find.text('Start'));
    await tester.pump();
  }

  String typed(WidgetTester tester) =>
      tester.widget<TextField>(field).controller!.text;

  bool canStart(WidgetTester tester) =>
      tester
          .widget<FilledButton>(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(FilledButton),
            ),
          )
          .onPressed !=
      null;

  Finder chip(String name) => find.widgetWithText(InputChip, name);
  Finder offered(String name) => find.descendant(
    of: find.byType(Dialog),
    matching: find.widgetWithText(ListTile, name),
  );

  /// Who the open conversation is with, besides the user.
  Set<String>? openedWith(WidgetTester tester) {
    final view = find.byType(ChatView);
    if (view.evaluate().isEmpty) return null;
    return tester
        .widget<ChatView>(view)
        .conversation
        .othersThan(chat.me)
        .toSet();
  }

  Future<void> finish(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    for (var i = 0; i < 100 && !closed; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(seconds: 1));
    }
    expect(closed, isTrue);
    await tester.runAsync(relay.stop);
  }

  testWidgets('the QR code of someone adds them', (tester) async {
    final camera = _Camera();
    CameraPlatform.instance = camera;
    await openDialog(tester);
    final scan = find.byTooltip('Scan a QR code');
    // the codes are read outside of the clock of the test
    Future<void> until(bool Function() isSo) async {
      for (var i = 0; i < 200 && !isSo(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(isSo(), isTrue);
    }

    final refusal = find.textContaining('may not use the camera');
    final filming = find.byWidgetPredicate(
      (widget) =>
          widget is BarcodeScanner && widget.controller!.value.isScanning,
    );

    camera.isRefused = true;
    await tester.tap(scan);
    await until(() => refusal.evaluate().isNotEmpty);
    camera.isRefused = false;
    await tester.tap(find.text('Try again'));
    await until(() => filming.evaluate().isNotEmpty);
    expect(refusal, findsNothing);

    camera.see('https://example.com');
    await until(
      () => find
          .text('This is not the QR code of a person.')
          .evaluate()
          .isNotEmpty,
    );

    // someone else comes in view before the screen is gone
    final screen = tester.widget<BarcodeScanner>(filming);
    camera.see('nostr:${Npub(bob).encode()}');
    await until(() => find.byType(InputChip).evaluate().isNotEmpty);
    expect(filming, findsOneWidget);
    var isCarolSeen = false;
    screen.controller!.barcodes.first.then((_) => isCarolSeen = true);
    camera.see('nostr:${Npub(carol).encode()}');
    await until(() => isCarolSeen);
    await until(() => filming.evaluate().isEmpty);
    expect(scan, findsOneWidget);
    expect(find.byType(InputChip), findsOneWidget);
    await tester.tap(find.text('Start'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(openedWith(tester), {bob});
    await finish(tester);
  });

  testWidgets('a link opens the conversation with whom it names', (
    tester,
  ) async {
    // the app was opened by it
    links.value = 'nostr:${Nprofile(pubkey: bob, relays: const []).encode()}';
    await openDialog(tester);
    // the chat was opened outside of the clock of the test
    Future<void> settle() async {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
    }

    await settle();
    expect(openedWith(tester), {bob});

    links.value = 'nostr:${Npub(carol).encode()}';
    await settle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(openedWith(tester), {carol});

    links.value = 'nostr:${Note('a' * 64).encode()}';
    await settle();
    expect(find.text('This link does not lead to a person.'), findsOneWidget);
    expect(openedWith(tester), {carol});
    expect(links.value, isNull);
    await finish(tester);
  });

  test('a pubkey is read in a link, a code or the page of a client', () {
    final npub = Npub(bob).encode();
    for (final text in [
      npub,
      'nostr:$npub',
      'nostr://$npub',
      'NOSTR:${npub.toUpperCase()}',
      'https://njump.me/$npub?from=qr',
      invitationOf(bob),
      'nostr:${Nprofile(pubkey: bob, relays: [RelayUrl.parse('wss://relay.test')]).encode()}',
    ]) {
      expect(pubkeyIn(text), bob, reason: text);
    }
    for (final text in [
      '',
      'hello',
      '${npub}q',
      'nostr:${Note('a' * 64).encode()}',
      const Bip340SignerFactory().generateKeyPair().privateKey,
    ]) {
      expect(pubkeyIn(text), isNull, reason: text);
    }
  });

  test('only a page of iolite invites to write to someone', () {
    final npub = Npub(bob).encode();
    expect(inviterIn(Uri.parse(invitationOf(bob))), bob);
    for (final other in [
      'https://iolite.uid.ovh/',
      'https://iolite.uid.ovh/#/',
      'https://njump.me/#$npub',
      'nostr:$npub',
    ]) {
      expect(inviterIn(Uri.parse(other)), isNull, reason: other);
    }
  });

  test('the system gives the links of people, among others', () {
    final npub = Npub(bob).encode();
    for (final link in [
      'nostr:$npub',
      'NOSTR:${npub.toUpperCase()}',
      // the home screen says that it opens people only
      'nostr:${Note('a' * 64).encode()}',
      invitationOf(bob),
    ]) {
      expect(NostrLinks.isForPerson(link), isTrue, reason: link);
    }
    for (final link in [
      'https://iolite.uid.ovh/',
      'https://iolite.uid.ovh/#/',
      'https://njump.me/#$npub',
      'com.nogringo.iolite://share',
    ]) {
      expect(NostrLinks.isForPerson(link), isFalse, reason: link);
    }
  });

  group('the home screen opens iolite with the same address each time', () {
    final npub = Npub(bob).encode();
    late LocalStore store;

    setUp(() {
      store = SqliteLocalStore.inMemory();
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    });
    tearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      BrowserPage.current = const BrowserPage();
      await store.close();
    });

    Future<NostrLinks> launch() async =>
        (await NostrLinks.load(store))..launchedWith(npub);

    test('and the invitation counts until it was opened', () async {
      BrowserPage.current = const BrowserPage(
        isWebKit: true,
        isInstalled: true,
      );
      expect((await launch()).value, npub);
      final links = await launch();
      expect(links.take(), npub);
      await pumpEventQueue();

      final next = await launch();
      expect(next.value, isNull);
      // another one, while it runs
      final information = RouteInformation(uri: Uri.parse(npub));
      await next.didPushRouteInformation(information);
      expect(next.value, npub);
    });

    test('but in a tab, whoever opens it again wants it again', () async {
      BrowserPage.current = const BrowserPage(isWebKit: true);
      expect((await launch()).take(), npub);
      await pumpEventQueue();
      expect((await launch()).value, npub);
    });
  });

  test('a new address of the page counts when it names someone', () async {
    Future<String?> opened(String route) async {
      final links = NostrLinks();
      final information = RouteInformation(uri: Uri.parse(route));
      // or the navigator would look for a screen of that name
      expect(await links.didPushRouteInformation(information), isTrue);
      return links.value;
    }

    final npub = Npub(bob).encode();
    expect(await opened(npub), npub);
    expect(await opened('/$npub'), '/$npub');
    expect(await opened('/'), isNull);
    expect(await opened('settings'), isNull);
  });

  testWidgets('a name@domain address opens the conversation with its key', (
    tester,
  ) async {
    await openDialog(tester);
    await start(tester, 'Bob@example.com');
    await tester.pump(const Duration(seconds: 1));

    expect(asked, [
      Uri.parse('https://example.com/.well-known/nostr.json?name=bob'),
    ]);
    expect(find.byType(AlertDialog), findsNothing);
    expect(openedWith(tester), {bob});
    await finish(tester);
  });

  testWidgets('an npub and an address start a group', (tester) async {
    await openDialog(tester);
    await start(tester, '${Npub(carol).encode()} bob@example.com');
    await tester.pump(const Duration(seconds: 1));

    expect(openedWith(tester), {bob, carol});
    await finish(tester);
  });

  testWidgets('a pasted key shows who it is before the conversation opens', (
    tester,
  ) async {
    await openDialog(tester);
    expect(canStart(tester), isFalse);

    await type(tester, invitationOf(carol));
    expect(chip('Carole Été'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove Carole Été'));
    await tester.pumpAndSettle();

    // the name in an address, which its domain ties to a key
    await type(tester, '${Npub(carol).encode()}@example.com');
    expect(find.byType(InputChip), findsNothing);

    await type(tester, 'nostr:${Npub(bob).encode()}');
    expect(chip('Bob'), findsOneWidget);
    expect(typed(tester), isEmpty);
    expect(canStart(tester), isTrue);
    expect(openedWith(tester), isNull);

    await tester.tap(find.byTooltip('Remove Bob'));
    await tester.pumpAndSettle();
    expect(chip('Bob'), findsNothing);
    expect(canStart(tester), isFalse);
    await finish(tester);
  });

  testWidgets('Enter adds an address and keeps the focus, then starts', (
    tester,
  ) async {
    await openDialog(tester);
    await type(tester, 'bob@example.com');
    expect(find.byTooltip('Add bob@example.com'), findsOneWidget);
    await enter(tester);
    expect(chip('Bob'), findsOneWidget);
    expect(typed(tester), isEmpty);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    expect(openedWith(tester), isNull);

    await enter(tester);
    expect(openedWith(tester), {bob});
    await finish(tester);
  });

  testWidgets('a pasted list adds everyone in it', (tester) async {
    await openDialog(tester);
    await type(
      tester,
      '${Npub(carol).encode()}\nbob@example.com\n${Npub(dave).encode()}',
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(InputChip), findsNWidgets(3));
    expect(typed(tester), isEmpty);

    await tester.tap(find.text('Start group'));
    await tester.pump(const Duration(seconds: 1));
    expect(openedWith(tester), {bob, carol, dave});
    await finish(tester);
  });

  testWidgets('the people the user talks to are found by their name', (
    tester,
  ) async {
    await openDialog(
      tester,
      wroteTo: [
        {bob, carol},
        {dave},
      ],
      blocked: {dave},
    );
    expect(offered('Bob'), findsOneWidget);
    expect(offered('Carole Été'), findsOneWidget);
    // blocked
    expect(offered('Dave'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(ListTile),
      ),
      findsNWidgets(3),
    );

    // a letter of every npub
    await type(tester, 'e');
    expect(offered('Bob'), findsNothing);
    await type(tester, 'ete');
    await enter(tester);
    expect(chip('Carole Été'), findsOneWidget);
    expect(offered('Carole Été'), findsNothing);
    expect(typed(tester), isEmpty);
    expect(find.text('Start'), findsOneWidget);

    await tester.tap(offered('Bob'));
    await tester.pumpAndSettle();
    expect(asked, isEmpty);
    await tester.tap(find.text('Start group'));
    await tester.pump(const Duration(seconds: 1));
    expect(openedWith(tester), {bob, carol});
    await finish(tester);
  });

  /// The names in the list, from the top.
  List<String?> listed(WidgetTester tester) => [
    for (final tile in tester.widgetList<ListTile>(
      find.descendant(of: find.byType(Dialog), matching: find.byType(ListTile)),
    ))
      tester
          .widget<Text>(
            find.descendant(
              of: find.byWidget(tile.title!),
              matching: find.byType(Text),
              matchRoot: true,
            ),
          )
          .data,
  ];

  testWidgets('the people the user follows come after those they talk to', (
    tester,
  ) async {
    final erin = newPubkey();
    final eloi = newPubkey();
    final zoe = newPubkey();
    final nameless = newPubkey();
    names.names.addAll({erin: 'erin', eloi: 'Éloi', zoe: 'Zoe'});
    await openDialog(
      tester,
      wroteTo: [
        {dave},
        {bob},
      ],
      blocked: {dave},
      follows: {nameless, zoe, erin, eloi, bob, dave, 'not a pubkey'},
      // room for all of them
      size: const Size(500, 900),
    );
    expect(listed(tester), [
      'Notes to yourself',
      'Bob',
      'Éloi',
      'erin',
      'Zoe',
      shortNpub(nameless),
    ]);
    // the relays of each are not asked to show the list
    expect(names.fetched.intersection({erin, eloi, zoe, nameless}), isEmpty);

    // whoever the relay finds first, the one the user follows is picked
    search.answer = (_) async => [
      (pubkey: carol, profile: const Profile(name: 'Zoe')),
      (pubkey: zoe, profile: const Profile(name: 'Zoe')),
    ];
    await type(tester, 'zoe');
    await searched(tester);
    expect(listed(tester), ['Zoe', 'Zoe']);
    await enter(tester);
    expect(names.fetched, contains(zoe));
    await tester.tap(find.text('Start'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(openedWith(tester), {zoe});
    await finish(tester);
  });

  testWidgets('someone the user named is found by either name, without a '
      'conversation', (tester) async {
    await openDialog(
      tester,
      wroteTo: [
        {carol},
      ],
      named: {bob: 'Uncle Marc'},
    );
    expect(listed(tester), ['Notes to yourself', 'Carole Été', 'Uncle Marc']);
    await type(tester, 'marc');
    expect(listed(tester), ['Uncle Marc']);
    await type(tester, 'bob');
    expect(listed(tester), ['Uncle Marc']);
    await enter(tester);
    expect(chip('Uncle Marc'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('the people the user follows show before all the names came', (
    tester,
  ) async {
    final late = Completer<void>();
    names.watchAfter = late.future;
    await openDialog(tester);
    expect(listed(tester), ['Notes to yourself']);

    // the list comes from the relays once the dialog is open
    await tester.runAsync(() async {
      await chat.store.putFollows({carol});
      await chat.openQuietly();
    });
    chat.setBlocked(dave, true);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(find.bySemanticsLabel('Working'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.bySemanticsLabel('Working'), findsNothing);
    expect(listed(tester), ['Notes to yourself', shortNpub(carol)]);

    late.complete();
    await tester.pump();
    await tester.pump();
    expect(listed(tester), ['Notes to yourself', 'Carole Été']);
    await finish(tester);
  });

  testWidgets('one tap opens the notes to oneself, under that name', (
    tester,
  ) async {
    await openDialog(tester);
    await tester.tap(offered('Notes to yourself'));
    // a second tap while the dialog fades out closes nothing else
    await tester.tap(offered('Notes to yourself'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(openedWith(tester), {chat.me});
    final header = find.descendant(
      of: find.byType(ChatView),
      matching: find.text('Notes to yourself'),
    );
    expect(header, findsOneWidget);

    await tester.runAsync(() async {
      await chat.send({chat.me}, 'buy bread');
      // the chat tells of its changes a moment later
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(find.text('Notes to yourself'), findsNWidgets(2));
    await finish(tester);
  });

  testWidgets('the notes to oneself are found by the name of the user, after '
      'those who go by it', (tester) async {
    await openDialog(
      tester,
      wroteTo: [
        {bob},
      ],
    );
    names.names[chat.me] = 'Bobby';
    await tester.runAsync(
      () => tester
          .widget<HomeScreen>(find.byType(HomeScreen))
          .session
          .services
          .profiles
          .of(chat.me),
    );
    await type(tester, 'bob');
    expect(listed(tester), ['Bob', 'Notes to yourself']);
    await type(tester, 'your notes');
    expect(listed(tester), ['Notes to yourself']);

    // a group needs nobody to add themselves
    await type(tester, 'bob');
    await enter(tester);
    expect(chip('Bob'), findsOneWidget);
    expect(offered('Notes to yourself'), findsNothing);
    await tester.tap(find.byTooltip('Remove Bob'));
    await tester.pumpAndSettle();

    await type(tester, 'bobby');
    await enter(tester);
    expect(openedWith(tester), {chat.me});
    await finish(tester);
  });

  testWidgets('says when a name is nobody the user talks to', (tester) async {
    await openDialog(
      tester,
      wroteTo: [
        {bob},
      ],
    );
    await type(tester, Npub(bob).encode().substring(0, 12));
    expect(offered('Bob'), findsOneWidget);

    await type(tester, 'zed');
    await searched(tester);
    expect(find.textContaining('Nobody found for "zed".'), findsOneWidget);
    expect(canStart(tester), isFalse);

    // an address is not a name to look for
    await type(tester, 'zed@example');
    expect(find.textContaining('Nobody found'), findsNothing);
    await finish(tester);
  });

  testWidgets('someone the user never wrote to is found by their name', (
    tester,
  ) async {
    final liar = newPubkey();
    final russ = newPubkey();
    answer = (_) async => http.Response(
      jsonEncode({
        'names': {'russ': russ, '_': russ},
      }),
      200,
    );
    search.answer = (_) async => [
      (
        pubkey: russ,
        profile: const Profile(name: 'Russ', address: '_@russ.example'),
      ),
      (
        pubkey: liar,
        profile: const Profile(name: 'Russ', address: 'russ@example.com'),
      ),
    ];
    await openDialog(tester);
    await type(tester, 'ru');
    await type(tester, 'russ');
    expect(search.asked, isEmpty);
    expect(find.bySemanticsLabel('Working'), findsOneWidget);
    await searched(tester);
    await tester.pumpAndSettle();
    expect(search.asked, ['russ']);

    // only the address its domain confirms shows
    expect(offered('Russ'), findsNWidgets(2));
    expect(offered('russ.example'), findsOneWidget);
    expect(offered('russ@example.com'), findsNothing);
    expect(offered(shortNpub(liar)), findsOneWidget);

    await enter(tester);
    expect(chip('Russ'), findsOneWidget);
    expect(typed(tester), isEmpty);
    expect(offered('Russ'), findsNothing);
    await tester.tap(find.text('Start'));
    await tester.pump(const Duration(seconds: 1));
    expect(openedWith(tester), {russ});
    await finish(tester);
  });

  testWidgets('the search leaves out the user, those they blocked and those '
      'already offered', (tester) async {
    await openDialog(
      tester,
      wroteTo: [
        {bob},
        {dave},
      ],
      blocked: {dave},
    );
    search.answer = (_) async => [
      for (final pubkey in [carol, chat.me, dave, bob])
        (pubkey: pubkey, profile: const Profile(name: 'Bobby')),
    ];
    await type(tester, 'bob');
    await searched(tester);
    final names = tester
        .widgetList<Text>(
          find.descendant(
            of: find.descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(ListTile),
            ),
            matching: find.byType(Text),
          ),
        )
        .map((text) => text.data)
        .where((text) => text!.startsWith('Bob'));
    // who the user talks to comes first
    expect(names, ['Bob', 'Bobby']);
    await finish(tester);
  });

  testWidgets('Enter picks nobody found for another name', (tester) async {
    final late = Completer<List<FoundPerson>?>();
    search.answer = (name) => name == 'russ'
        ? Future.value([(pubkey: carol, profile: const Profile(name: 'Russ'))])
        : late.future;
    await openDialog(tester);
    await type(tester, 'russ');
    await searched(tester);
    await type(tester, 'russell');
    await enter(tester);
    expect(offered('Russ'), findsOneWidget);
    expect(find.byType(InputChip), findsNothing);

    late.complete([(pubkey: dave, profile: const Profile(name: 'Russell'))]);
    await tester.pump();
    await tester.pump();
    expect(offered('Russ'), findsNothing);
    await enter(tester);
    expect(find.byType(InputChip), findsOneWidget);
    await tester.tap(find.text('Start'));
    await tester.pump(const Duration(seconds: 1));
    expect(openedWith(tester), {dave});
    await finish(tester);
  });

  testWidgets('says when the search is silent, and Enter asks it again', (
    tester,
  ) async {
    search.answer = (_) async => null;
    await openDialog(tester);
    await type(tester, 'russ');
    await searched(tester);
    expect(find.textContaining('The search did not answer.'), findsOneWidget);

    search.answer = (_) async => const [];
    await enter(tester);
    await tester.pump();
    expect(search.asked, ['russ', 'russ']);
    expect(find.textContaining('Nobody found for "russ".'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('only a name is searched for, never a key or an address', (
    tester,
  ) async {
    await openDialog(tester);
    for (final text in [
      'nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5',
      'my key is nsec1vl029mg',
      Npub(bob).encode().substring(0, 30),
      'bob@example.com',
      'A message that was copied from another conversation by mistake',
    ]) {
      await type(tester, text);
      await searched(tester);
    }
    expect(search.asked, isEmpty);
    await finish(tester);
  });

  testWidgets('a name left in the field is not forgotten by Start', (
    tester,
  ) async {
    await openDialog(tester);
    await type(tester, Npub(carol).encode());
    await start(tester, 'bo');
    expect(find.textContaining('"bo" is not an address'), findsOneWidget);
    expect(openedWith(tester), isNull);

    await type(tester, '');
    expect(find.textContaining('"bo" is not an address'), findsNothing);
    await finish(tester);
  });

  testWidgets('fits a phone with its keyboard open, large text and many '
      'people', (tester) async {
    await openDialog(
      tester,
      wroteTo: [
        {bob},
        {carol},
      ],
      size: const Size(360, 740),
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await type(tester, Npub(dave).encode());
    await tester.pumpAndSettle();
    expect(chip('Dave').hitTestable(), findsOneWidget);
    expect(offered('Carole Été').hitTestable(), findsOneWidget);

    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await type(
      tester,
      [for (var i = 0; i < 20; i++) Npub(newPubkey()).encode()].join('\n'),
    );
    await tester.pumpAndSettle();
    expect(find.byType(InputChip), findsNWidgets(21));
    expect(field.hitTestable(), findsOneWidget);

    // on its side
    tester.view.physicalSize = const Size(740, 360);
    tester.view.viewInsets = const FakeViewPadding(bottom: 180);
    await tester.pumpAndSettle();
    expect(find.byType(InputChip), findsNWidgets(21));
    await finish(tester);
  });

  testWidgets('says which address does not exist, and asks nobody about a '
      'text that is not one', (tester) async {
    await openDialog(tester);
    await type(tester, 'bob@example.com nobody');
    expect(canStart(tester), isFalse);
    await enter(tester);
    expect(find.textContaining('"nobody" is not an address'), findsOneWidget);
    expect(asked, isEmpty);

    await start(tester, 'bob@example.com, zed@example.com');
    await tester.pump(const Duration(seconds: 1));
    expect(
      find.text('"zed@example.com" does not exist. Check its spelling.'),
      findsOneWidget,
    );
    // who was found is in, and only the other is left to correct
    expect(chip('Bob'), findsOneWidget);
    expect(typed(tester), 'zed@example.com');
    expect(openedWith(tester), isNull);
    await finish(tester);
  });

  testWidgets('a domain that did not answer is asked again on a retry', (
    tester,
  ) async {
    final works = answer;
    answer = (_) async => throw http.ClientException('unreachable');
    await openDialog(tester);
    await start(tester, 'bob@example.com');
    await tester.pump(const Duration(seconds: 1));
    expect(
      find.textContaining('"bob@example.com" could not be looked up.'),
      findsOneWidget,
    );

    answer = works;
    await tester.tap(find.text('Start'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(openedWith(tester), {bob});
    await finish(tester);
  });

  testWidgets('an answer that comes while the cancelled dialog fades out '
      'opens nothing and closes nothing', (tester) async {
    final late = Completer<http.Response>();
    final works = answer;
    answer = (_) => late.future;
    await openDialog(tester);
    await start(tester, 'bob@example.com');
    expect(find.bySemanticsLabel('Working'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Start'))
          .onPressed,
      isNull,
    );

    await tester.tap(find.text('Cancel'));
    await tester.pump();
    late.complete(await works(Uri()));
    await tester.pump();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(openedWith(tester), isNull);
    await finish(tester);
  });
}
