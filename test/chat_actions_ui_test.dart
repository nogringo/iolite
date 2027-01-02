import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/link_previews.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/file_widgets.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/link_text.dart';
import 'package:iolite/src/ui/moderation.dart';
import 'package:iolite/src/ui/voice_recorder.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_blossom.dart';
import 'fake_invoice.dart';
import 'local_chat.dart';
import 'local_files.dart';
import 'local_only.dart';
import 'moody_signer.dart';
import 'silent_pictures.dart';

const _server = 'https://one.blossom.test';

final _png = base64.decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA'
  '60e6kgAAAABJRU5ErkJggg==',
);

class _Named implements MetadataFetcher {
  final String profileName;
  final String? picture;

  _Named(this.profileName, {this.picture});

  @override
  Stream<Nip01Event> watch(String pubkey) => Stream.value(
    Nip01Event(
      pubkey: pubkey,
      kind: 0,
      tags: const [],
      content: jsonEncode({'name': profileName, 'picture': ?picture}),
    ),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRecorder implements VoiceRecorder {
  final bool isAllowed;
  final calls = <String>[];

  _FakeRecorder({this.isAllowed = true});

  @override
  Future<bool> start() async {
    calls.add('start');
    return isAllowed;
  }

  @override
  Future<({Uint8List bytes, String mimeType})?> stop() async {
    calls.add('stop');
    return (bytes: Uint8List(2000), mimeType: 'audio/mp4');
  }

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() async => calls.add('dispose');
}

/// Gives the names of [names], by pubkey, and keeps who was looked for.
class _Directory implements MetadataFetcher {
  final Map<String, String> names;
  final watched = <String>[];

  _Directory(this.names);

  Nip01Event? _profileOf(String pubkey) => switch (names[pubkey]) {
    null => null,
    final name => Nip01Event(
      pubkey: pubkey,
      kind: 0,
      tags: const [],
      content: jsonEncode({'name': name}),
    ),
  };

  @override
  Stream<Nip01Event> watch(String pubkey) {
    watched.add(pubkey);
    return Stream.fromIterable([?_profileOf(pubkey)]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// People on one relay, and the screen of the first of them.
class _Scene {
  final WidgetTester tester;
  final relay = MockRelay();
  final blossom = FakeBlossom([_server]);
  final _closes = <Future<void> Function()>[];

  _Scene(this.tester);

  static Future<_Scene> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // a widget test refuses every connection, and the relay is on this machine
    HttpOverrides.global = LocalOnly();
    final scene = _Scene(tester);
    await tester.runAsync(scene.relay.start);
    return scene;
  }

  /// Someone who can be written to.
  Future<ChatService> someone({NostrSigner? identity}) async {
    final chat = await run(() async {
      final (chat, close) = await openChat(
        relay,
        blossom: blossom,
        identity: identity,
      );
      _closes.add(close);
      relay.publish(
        await chat.identity.sign(
          Nip01Event(
            pubkey: chat.me,
            kind: 10002,
            tags: [
              ['r', relay.url],
            ],
            content: '',
          ),
        ),
      );
      await chat.start();
      await chat.publishDmRelays([relay.url]);
      return chat;
    });
    await until(() => chat.hasDmRelays);
    return chat;
  }

  Future<T> run<T>(Future<T> Function() action) async =>
      (await tester.runAsync(action)) as T;

  /// What is done waits for the relay and for the timers of the test.
  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 150 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(done(), isTrue);
  }

  List<Nip01Event> wrapsFor(ChatService chat) => relay.matchingEvents(
    Filter(kinds: [GiftWrap.kGiftWrapEventKind], pTags: [chat.me]),
  );

  Future<void> show(
    ChatService chat,
    Conversation conversation, {
    VoidCallback? onRemoved,
    VoiceRecorder Function()? newRecorder,
    LinkPreviews? linkPreviews,
    void Function(Conversation conversation)? onOpen,
    MetadataFetcher? metadata,
    MetadataFetcher? indexed,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(
              metadata ?? NoProfile(),
              indexed: indexed,
              isStranger: indexed == null ? null : (_) => false,
            ),
            conversation: conversation,
            onRemoved: onRemoved,
            newRecorder: newRecorder ?? VoiceRecorder.new,
            linkPreviews: linkPreviews,
            onOpen: onOpen,
            nameOffer: const Text('name offer'),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> openMenu(String tooltip) async {
    await tester.tap(find.byTooltip(tooltip).last);
    await tester.pumpAndSettle();
  }

  /// With a long press, as a finger opens it. [of] a message, where there are
  /// several.
  Future<void> openMessageMenu({String? of}) async {
    final button = find.byTooltip('Message actions');
    final its = of == null
        ? button.last
        : find.descendant(
            of: find
                .ancestor(of: find.text(of), matching: find.byType(Row))
                .first,
            matching: button,
          );
    final row = tester.getRect(
      find.ancestor(of: its, matching: find.byType(Row)).first,
    );
    // on the edge of its bubble, clear of what it holds
    final isMine = tester.getCenter(its).dx < row.center.dx;
    await tester.longPressAt(
      Offset(isMine ? row.right - 8 : row.left + 8, row.center.dy),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pick(String entry) async {
    // over a button of the same name under the menu
    await tester.tap(find.text(entry).last);
    await tester.pumpAndSettle();
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    for (final close in _closes) {
      var closed = false;
      unawaited(close().whenComplete(() => closed = true));
      await until(() => closed);
    }
    await tester.runAsync(relay.stop);
    // the sockets a tap opened close on the clock of the test
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }
  }
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('a link opens from the text and from the menu', (tester) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final opened = <Object?>[];
    var isRefused = false;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'launch') opened.add((call.arguments as Map)['url']);
      return !isRefused;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    await scene.run(() => me.send({me.me}, 'https://example.com/gem'));
    await scene.show(me, me.conversations.single);

    // it takes two lines
    final text = tester.getTopLeft(find.text('https://example.com/gem'));
    await tester.tapAt(text + const Offset(20, 10));
    await tester.pumpAndSettle();
    expect(opened, ['https://example.com/gem']);

    isRefused = true;
    await scene.openMessageMenu();
    await scene.pick('Open example.com');
    expect(opened, hasLength(2));
    expect(find.text('This link could not be opened.'), findsOneWidget);
    await scene.close();
  });

  testWidgets('a Lightning invoice opens a wallet from its card and from the '
      'menu, but not for who asks to be paid', (tester) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final opened = <Object?>[];
    var isRefused = false;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'launch') opened.add((call.arguments as Map)['url']);
      return !isRefused;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    final invoice = fakeInvoice(amount: '21740n');
    await scene.run(() => bob.send({me.me}, 'the coffee:\n$invoice'));
    await scene.until(() => me.conversations.isNotEmpty);
    await scene.show(me, me.conversations.single);
    expect(find.text('the coffee:'), findsOneWidget);
    expect(find.text('2,174 sats'), findsOneWidget);
    expect(find.textContaining('lnbc'), findsNothing);
    expect(
      find.bySemanticsLabel(
        RegExp('the coffee:\nLightning invoice, 2,174 sats'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Pay'));
    await tester.pumpAndSettle();
    expect(opened, ['lightning:$invoice']);

    isRefused = true;
    await scene.openMessageMenu();
    expect(find.text('Copy the invoice of 2,174 sats'), findsOneWidget);
    await scene.pick('Pay the invoice of 2,174 sats');
    expect(opened, hasLength(2));
    expect(
      find.textContaining('No wallet opened on this device.'),
      findsOneWidget,
    );

    await scene.show(bob, bob.conversations.single);
    expect(find.text('2,174 sats'), findsOneWidget);
    expect(find.text('Pay'), findsNothing);
    await scene.openMessageMenu();
    expect(find.text('Copy the invoice of 2,174 sats'), findsOneWidget);
    expect(find.text('Pay the invoice of 2,174 sats'), findsNothing);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();
    await scene.close();
  });

  testWidgets('a public note shows as a card, which opens it in an app or else '
      'on a web page', (tester) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final opened = <Object?>[];
    var hasApp = true;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      final url = (call.arguments as Map)['url'] as String;
      if (call.method == 'launch') opened.add(url);
      return hasApp || !url.startsWith('nostr:');
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    final address = Nevent(eventId: 'a' * 64, kind: 1).encode();
    await scene.run(() => bob.send({me.me}, 'I agree:\nnostr:$address'));
    await scene.until(() => me.conversations.isNotEmpty);
    await scene.show(me, me.conversations.single);
    expect(find.text('I agree:'), findsOneWidget);
    expect(find.textContaining('nevent1'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp('I agree:\nPublic note')),
      findsOneWidget,
    );

    await tester.tap(find.text('Public note'));
    await tester.pumpAndSettle();
    expect(opened, ['nostr:$address']);

    opened.clear();
    hasApp = false;
    await scene.openMessageMenu();
    await scene.pick('Open the public note');
    expect(opened, ['nostr:$address', 'https://njump.me/$address']);

    // the system may give the address back to iolite
    opened.clear();
    hasApp = true;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await tester.tap(find.text('Public note'));
    await tester.pumpAndSettle();
    debugDefaultTargetPlatformOverride = null;
    expect(opened, ['https://njump.me/$address']);
    await scene.close();
  });

  testWidgets('someone a message mentions goes by their name, which opens the '
      'conversation with them, and their relays are not asked', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    final carol = Bip340SignerFactory().createWithNewKeyPair().publicKey;
    final dave = Bip340SignerFactory().createWithNewKeyPair().publicKey;
    final text =
        'ask nostr:${Nprofile(pubkey: carol).encode()} '
        'or nostr:${Npub(dave).encode()}';
    await scene.run(() => bob.send({me.me}, text));
    await scene.until(() => me.conversations.isNotEmpty);
    final withBob = me.conversations.single;
    final theirs = _Directory({bob.me: 'Bob'});
    final indexers = _Directory({carol: 'Carol'});
    final opened = <Conversation>[];
    await scene.show(
      me,
      withBob,
      metadata: theirs,
      indexed: indexers,
      onOpen: opened.add,
    );
    await tester.pumpAndSettle();
    final shown = 'ask Carol or ${shortNpub(dave)}';
    final words = find.text(shown, findRichText: true);
    expect(words, findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Bob, $shown, ')), findsOneWidget);
    expect(indexers.watched, unorderedEquals([carol, dave]));
    expect(theirs.watched, isNot(contains(carol)));
    expect(theirs.watched, isNot(contains(dave)));

    await tester.tapOnText(find.textRange.ofSubstring('Carol'));
    await tester.pumpAndSettle();
    expect(opened.single.othersThan(me.me), [carol]);

    await scene.openMessageMenu();
    expect(find.text('Write to ${shortNpub(dave)}'), findsOneWidget);
    await scene.pick('Write to Carol');
    expect(opened, hasLength(2));
    expect(opened.last.othersThan(me.me), [carol]);

    await scene.openMessageMenu();
    await scene.pick('Reply');
    expect(words, findsNWidgets(2), reason: 'and what is answered');
    await scene.close();
  });

  testWidgets('a link shows what its page says of itself, once its sender is '
      'accepted', (tester) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final opened = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'launch') opened.add((call.arguments as Map)['url']);
      return true;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final asked = <Uri>[];
    final previews = LinkPreviews(
      MockClient((request) async {
        asked.add(request.url);
        return http.Response(
          '<html><head><meta property="og:site_name" content="Gems">'
          '<meta property="og:title" content="All about iolite">'
          '<meta property="og:description" content="A blue stone"></head>',
          200,
          headers: {'content-type': 'text/html'},
        );
      }),
    );
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    await scene.run(() => bob.send({me.me}, 'look at https://example.com/gem'));
    await scene.until(() => me.conversations.isNotEmpty);
    await scene.show(me, me.conversations.single, linkPreviews: previews);
    expect(find.text('All about iolite'), findsNothing);
    expect(asked, isEmpty);

    await tester.tap(find.widgetWithText(FilledButton, 'Accept'));
    await scene.until(
      () => find.text('All about iolite').evaluate().isNotEmpty,
    );
    expect(find.text('Gems'), findsOneWidget);
    expect(find.text('A blue stone'), findsOneWidget);
    expect(asked, [Uri.parse('https://example.com/gem')]);

    await tester.tap(find.text('All about iolite'));
    await tester.pumpAndSettle();
    expect(opened, ['https://example.com/gem']);
    await scene.close();
  });

  testWidgets('an address that leads straight to an image shows the image in '
      'its place, which opens larger', (tester) async {
    final photo = File('test/fixtures/photo.png').readAsBytesSync();
    final previews = LinkPreviews(
      MockClient(
        (_) async => http.Response.bytes(
          photo,
          200,
          headers: {'content-type': 'image/png'},
        ),
      ),
    );
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    await scene.run(
      () =>
          me.send({me.me}, 'my dog\nhttps://example.com/dog.png\non the beach'),
    );
    await scene.show(me, me.conversations.single, linkPreviews: previews);
    final image = find.descendant(
      of: find.byType(LinkedImage),
      matching: find.byType(Image),
    );
    // decoded, or it has no size to tap
    await scene.until(
      () => image.evaluate().isNotEmpty && !tester.getSize(image).isEmpty,
    );
    expect(find.textContaining('example.com'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp('my dog\nImage\non the beach')),
      findsOneWidget,
    );
    expect(
      tester.getCenter(image).dy,
      inExclusiveRange(
        tester.getCenter(find.text('my dog')).dy,
        tester.getCenter(find.text('on the beach')).dy,
      ),
    );

    await tester.tap(image);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Save'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    await scene.close();
  });

  testWidgets('an address that leads straight to a video shows a card in its '
      'place, and stays where a mark touches it', (tester) async {
    final previews = LinkPreviews(
      MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          const Stream.empty(),
          200,
          contentLength: 42000000,
          headers: {'content-type': 'video/mp4'},
        ),
      ),
    );
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    const address = 'https://example.com/film.mp4';
    await scene.run(() => me.send({me.me}, address));
    await scene.run(() => me.send({me.me}, '[my film]($address)'));
    await scene.show(me, me.conversations.single, linkPreviews: previews);
    await scene.until(() => find.text('Video').evaluate().length == 2);
    expect(find.text('example.com'), findsNWidgets(2));
    expect(find.text('42.0 MB'), findsNWidgets(2));
    expect(find.textContaining(address), findsOneWidget);
    expect(find.textContaining('my film ($address)'), findsOneWidget);
    await scene.close();
  });

  testWidgets('a right click on a message opens its menu over the one of its '
      'text, beside the message, and a band across the view marks the message '
      'until it closes', (tester) async {
    final copied = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text']);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final scene = await _Scene.open(tester);
    tester.view.physicalSize = const Size(900, 700);
    final me = await scene.someone();
    await scene.run(() => me.send({me.me}, 'words to keep'));
    await scene.show(me, me.conversations.single);
    Color? colorOfBubble() {
      final bubble = find.ancestor(
        of: find.text('words to keep'),
        matching: find.byType(DecoratedBox),
      );
      return (tester.widget<DecoratedBox>(bubble.first).decoration
              as BoxDecoration)
          .color;
    }

    final band = find
        .ancestor(
          of: find.text('words to keep'),
          matching: find.byType(ColoredBox),
        )
        .first;
    Color colorOfBand() => tester.widget<ColoredBox>(band).color;

    final color = colorOfBubble();
    expect(colorOfBand(), Colors.transparent);
    // a computer shows the button of the menu until a mouse comes
    expect(
      tester
          .widget<Opacity>(
            find
                .ancestor(
                  of: find.byTooltip('Message actions'),
                  matching: find.byType(Opacity),
                )
                .first,
          )
          .opacity,
      1,
    );

    await tester.tap(
      find.text('words to keep'),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('Select all'), findsNothing);
    // the mouse selects it in the message
    expect(find.text('Select text'), findsNothing);
    expect(colorOfBubble(), color);
    expect(colorOfBand(), isNot(Colors.transparent));
    expect(tester.getSize(band).width, 900);
    final row = find
        .ancestor(of: find.text('words to keep'), matching: find.byType(Row))
        .first;
    Rect menu() => tester.getRect(
      find
          .ancestor(of: find.text('Delete'), matching: find.byType(Material))
          .first,
    );
    expect(menu().right, closeTo(tester.getRect(row).left - 8, 0.5));
    final delete = tester.element(find.text('Delete'));
    expect(
      DefaultTextStyle.of(delete).style.color,
      Theme.of(delete).colorScheme.error,
    );

    await scene.pick('Copy the text');
    expect(copied, ['words to keep']);
    expect(colorOfBand(), Colors.transparent);

    // its button opens it in the same place
    await scene.openMenu('Message actions');
    expect(menu().right, closeTo(tester.getRect(row).left - 8, 0.5));
    await scene.close();
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('the menu of a message from someone else opens on its right', (
    tester,
  ) async {
    final scene = await _Scene.open(tester);
    tester.view.physicalSize = const Size(900, 700);
    final me = await scene.someone();
    final other = await scene.someone();
    await scene.run(() => other.send({me.me}, 'from afar'));
    await scene.until(() => me.conversations.isNotEmpty);
    await scene.show(me, me.conversations.single);

    await tester.tap(
      find.text('from afar'),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    final row = find
        .ancestor(of: find.text('from afar'), matching: find.byType(Row))
        .first;
    final menu = find
        .ancestor(of: find.text('Reply'), matching: find.byType(Material))
        .first;
    expect(
      tester.getRect(menu).left,
      closeTo(tester.getRect(row).right + 8, 0.5),
    );
    await scene.close();
  });

  testWidgets('on a phone, a long press on a message opens its menu, which '
      'shows its text to select', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    await scene.run(() => me.send({me.me}, 'words to keep'));
    await scene.show(me, me.conversations.single);

    await tester.longPress(find.text('words to keep'));
    await tester.pumpAndSettle();
    expect(find.text('Reply'), findsOneWidget);
    // no word of it was selected
    expect(find.text('Select all'), findsNothing);

    await scene.pick('Select text');
    expect(find.text('Reply'), findsNothing);
    final shown = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(SelectableText),
    );
    expect(tester.widget<SelectableText>(shown).data, 'words to keep');
    await tester.longPress(shown);
    await tester.pumpAndSettle();
    expect(find.text('Select all'), findsOneWidget);

    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await scene.close();
  });

  testWidgets('a long press on the image of a message opens the menu of the '
      'message, not the image', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    await scene.run(() => me.sendBytes({me.me}, _png, mimeType: 'image/png'));
    await scene.show(me, me.conversations.single);
    // decoded, or it has no size to press
    await scene.until(
      () =>
          find.byType(Image).evaluate().isNotEmpty &&
          !tester.getSize(find.byType(Image)).isEmpty,
    );

    await tester.longPress(find.byType(Image));
    await tester.pumpAndSettle();
    expect(find.text('Reply'), findsOneWidget);
    expect(find.text('Save'), findsNothing);
    expect(find.byTooltip('Close'), findsNothing);
    await scene.close();
  });

  testWidgets('a swipe to the right answers a message, once it went far '
      'enough', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final other = await scene.someone();
    await scene.run(() => other.send({me.me}, 'from afar'));
    await scene.until(() => me.conversations.isNotEmpty);
    await scene.run(() => me.send({other.me}, 'mine'));
    await scene.show(me, me.conversations.single);
    final message = find.text('from afar').first;
    final place = tester.getTopLeft(message);

    Future<void> swipe(Offset by) async {
      await tester.timedDrag(message, by, const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
    }

    // too short, the other way, down the list, and more down than aside
    for (final other in const [
      Offset(50, 0),
      Offset(-200, 0),
      Offset(0, 200),
      Offset(100, 150),
    ]) {
      await swipe(other);
      expect(find.textContaining('Replying to'), findsNothing);
    }

    // the message follows the finger, over the arrow of an answer
    final finger = await tester.startGesture(tester.getCenter(message));
    await finger.moveBy(const Offset(40, 0));
    await finger.moveBy(const Offset(30, 0));
    await tester.pump();
    expect(tester.getTopLeft(message), place + const Offset(30, 0));
    expect(find.byIcon(Icons.reply), findsOneWidget);
    await finger.up();
    await tester.pumpAndSettle();
    expect(find.textContaining('Replying to'), findsNothing);
    expect(find.byIcon(Icons.reply), findsNothing);

    await swipe(const Offset(120, 0));
    expect(find.textContaining('Replying to'), findsOneWidget);
    expect(tester.getTopLeft(message).dx, place.dx);

    // one of the user stays on its side, and keeps what it holds
    await tester.tap(find.byTooltip('Cancel the reply'));
    await tester.pumpAndSettle();
    final mine = tester.getTopLeft(find.text('mine'));
    final held = tester.state(find.byType(LinkText).last);
    final thumb = await tester.startGesture(
      tester.getCenter(find.text('mine')),
    );
    await thumb.moveBy(const Offset(40, 0));
    await thumb.moveBy(const Offset(30, 0));
    await tester.pump();
    expect(tester.getTopLeft(find.text('mine')), mine + const Offset(30, 0));
    expect(tester.state(find.byType(LinkText).last), same(held));
    // it goes no further than it needs to, and waits for the finger to come
    // back as far before it gives up
    await thumb.moveBy(const Offset(200, 0));
    await thumb.moveBy(const Offset(-150, 0));
    await tester.pump();
    expect(tester.getTopLeft(find.text('mine')), mine + const Offset(64, 0));
    await thumb.moveBy(const Offset(-60, 0));
    await thumb.up();
    await tester.pumpAndSettle();
    expect(find.textContaining('Replying to'), findsNothing);
    expect(tester.getTopLeft(find.text('mine')), mine);

    // a mouse selects the text with the same move
    await tester.drag(
      message,
      const Offset(120, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Replying to'), findsNothing);
    await scene.close();
  });

  testWidgets('a thumb that starts a scroll sideways scrolls the '
      'conversation, and moves no message', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    await scene.run(() async {
      for (var i = 0; i < 30; i++) {
        await me.send({me.me}, 'message $i');
      }
    });
    await scene.show(me, me.conversations.single);

    final message = find.text('message 27');
    final place = tester.getTopLeft(message);
    // further aside than a scroll needs, but not twice as far
    final thumb = await tester.startGesture(tester.getCenter(message));
    await thumb.moveBy(const Offset(30, 0));
    await thumb.moveBy(const Offset(0, 30));
    await thumb.moveBy(const Offset(80, 60));
    await tester.pump();
    expect(find.byIcon(Icons.reply), findsNothing);
    await thumb.up();
    await tester.pumpAndSettle();
    expect(find.textContaining('Replying to'), findsNothing);
    expect(tester.getTopLeft(message).dx, place.dx);
    expect(tester.getTopLeft(message).dy, greaterThan(place.dy));
    await scene.close();
  });

  testWidgets('a quote leads to the message it quotes, and a button back to '
      'the latest', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    await scene.run(() async {
      // those of one second have no order of their own
      Future<void> nextSecond() =>
          Future.delayed(const Duration(milliseconds: 1100));
      await me.send({me.me}, 'the question');
      final question = me.conversations.single.last!;
      await nextSecond();
      for (var i = 0; i < 30; i++) {
        await me.send({me.me}, 'message $i');
      }
      await nextSecond();
      await me.send({me.me}, 'the answer', replyTo: question);
    });
    final conversation = me.conversations.single;
    await scene.show(me, conversation);
    Finder shown(String text) => find.text(text).hitTestable();
    expect(shown('the answer'), findsOneWidget);
    expect(find.byTooltip('Latest messages'), findsNothing);

    // the quote alone: the message is far above
    await tester.tap(shown('the question'));
    await tester.pumpAndSettle();
    expect(shown('the question'), findsOneWidget);
    expect(shown('the answer'), findsNothing);

    await tester.tap(find.byTooltip('Latest messages'));
    await tester.pumpAndSettle();
    expect(shown('the answer'), findsOneWidget);

    await scene.openMessageMenu(of: 'the answer');
    await scene.pick('Go to the original message');
    expect(shown('the answer'), findsNothing);
    expect(tester.takeException(), isNull);
    await scene.close();
  });

  testWidgets('a group shows who reacted', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    final carol = await scene.someone();
    await scene.run(() => me.send({bob.me, carol.me}, 'hello both'));
    await scene.until(() => bob.conversations.isNotEmpty);
    final conversation = me.conversations.single;
    final message = conversation.last!;
    await scene.run(
      () => bob.toggleReaction(bob.conversations.single.last!, '👍'),
    );
    await scene.run(() => me.toggleReaction(message, '👍'));
    await scene.until(() => me.reactionsOf(message)['👍']?.length == 2);
    await scene.show(me, conversation);
    await tester.pumpAndSettle();
    final names = '${shortNpub(bob.me)}, You';
    expect(find.bySemanticsLabel('👍, 2 reactions, $names'), findsOneWidget);

    await tester.longPress(find.text('👍 2'));
    await tester.pumpAndSettle();
    expect(find.text('Reactions'), findsOneWidget);
    expect(find.text('You'), findsOneWidget);
    expect(find.text('👍'), findsNWidgets(2));
    await scene.pick('Close');
    // the long press gave nothing back
    expect(me.reactionsOf(message)['👍'], hasLength(2));
    await scene.close();
  });

  testWidgets('any emoji is given from the menu of a message', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    await scene.run(() => me.send({bob.me}, 'hello'));
    final conversation = me.conversations.single;
    await scene.show(me, conversation);
    await tester.pumpAndSettle();

    await scene.openMessageMenu();
    await tester.tap(find.byTooltip('Other reactions'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.pets));
    await tester.pumpAndSettle();
    await tester.tap(find.text('🐶'));
    await tester.pumpAndSettle();
    await scene.until(() => me.reactionsOf(conversation.last!).isNotEmpty);
    expect(me.reactionsOf(conversation.last!), {
      '🐶': {me.me},
    });
    await scene.close();
  });

  testWidgets(
    'an emoji goes where the cursor is, on a computer',
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
    (tester) async {
      final scene = await _Scene.open(tester);
      final me = await scene.someone();
      final bob = await scene.someone();
      await scene.run(() => me.send({bob.me}, 'hello'));
      await scene.show(me, me.conversations.single);
      await tester.pumpAndSettle();

      final field = find.byType(TextField);
      await tester.enterText(field, 'hi there');
      final input = tester.widget<TextField>(field).controller!;
      input.selection = const TextSelection.collapsed(offset: 2);
      await tester.tap(find.byTooltip('Emoji'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('😀'));
      await tester.pumpAndSettle();
      expect(input.text, 'hi😀 there');
      expect(input.selection, const TextSelection.collapsed(offset: 4));
      await scene.close();
    },
  );

  testWidgets('the address of someone opens the conversation with them, and '
      'no browser', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final carol = const Bip340SignerFactory().createWithNewKeyPair().publicKey;
    await scene.run(() => me.send({me.me}, invitationOf(carol)));
    Conversation? opened;
    await scene.show(
      me,
      me.conversationWith({me.me}),
      onOpen: (to) => opened = to,
    );
    final links = <TapGestureRecognizer>[];
    for (final text in tester.widgetList<Text>(find.byType(Text))) {
      text.textSpan?.visitChildren((span) {
        if (span case TextSpan(:final TapGestureRecognizer recognizer)) {
          links.add(recognizer);
        }
        return true;
      });
    }
    links.single.onTap!();
    expect(opened!.id, me.conversationWith({carol}).id);
    await scene.close();
  });

  testWidgets('a message is forwarded to the conversation picked, which then '
      'opens', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    final carol = await scene.someone();
    await scene.run(() => me.send({carol.me}, 'hi Carol'));
    await scene.run(() => bob.send({me.me}, 'the **news**'));
    final withBob = me.conversationWith({bob.me});
    await scene.until(() => withBob.messages.isNotEmpty);
    Conversation? opened;
    await scene.show(me, withBob, onOpen: (to) => opened = to);
    expect(find.text('the news'), findsOneWidget);

    await scene.openMessageMenu();
    await scene.pick('Forward');
    expect(find.text('Forward to'), findsOneWidget);
    final offered = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(ListTile),
    );
    // the conversation it comes from is not among them
    expect(offered, findsOneWidget);
    await tester.tap(offered);
    await scene.until(() => opened != null);
    expect(opened!.id, me.conversationWith({carol.me}).id);
    await tester.pumpAndSettle();
    expect(find.text('Forward to'), findsNothing);
    await scene.until(
      () => carol.conversations.firstOrNull?.messages.length == 2,
    );
    expect(carol.conversations.single.last!.content, 'the **news**');
    await scene.close();
  });

  testWidgets('a message the user sent is deleted for them alone, or for '
      'everyone', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    await scene.run(() => me.send({bob.me}, 'one'));
    await scene.run(() => me.send({bob.me}, 'two'));
    await scene.until(
      () => bob.conversations.firstOrNull?.messages.length == 2,
    );
    final conversation = me.conversations.single;
    await scene.show(me, conversation);

    await scene.openMessageMenu(of: 'one');
    await scene.pick('Delete');
    expect(tester.takeException(), isNull);
    await tester.tap(find.widgetWithText(TextButton, 'Delete for me'));
    await scene.until(() => conversation.messages.length == 1);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);

    await scene.openMessageMenu(of: 'two');
    await scene.pick('Delete');
    await tester.tap(find.widgetWithText(FilledButton, 'Delete for everyone'));
    await scene.until(() => bob.conversations.single.messages.length == 1);
    expect(bob.conversations.single.messages.single.content, 'one');
    await scene.close();
  });

  testWidgets('the message a draft answers is there again when the '
      'conversation is', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    await scene.run(() => me.send({bob.me}, 'a question'));
    final conversation = me.conversations.single;
    await scene.show(me, conversation);
    await scene.openMessageMenu();
    await scene.pick('Reply');
    await tester.enterText(find.byType(TextField), 'an answer');
    await tester.pump();
    expect(find.byTooltip('Cancel the reply'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await scene.show(me, conversation);
    expect(find.text('an answer'), findsOneWidget);
    expect(find.byTooltip('Cancel the reply'), findsOneWidget);

    await tester.tap(find.byTooltip('Send'));
    await scene.until(() => conversation.messages.length == 2);
    await tester.pump();
    expect(me.repliedTo(conversation.last!)?.content, 'a question');
    expect(find.byTooltip('Cancel the reply'), findsNothing);
    expect(me.draftReply(conversation.id), isNull);
    expect(me.draft(conversation.id), isEmpty);
    await scene.close();
  });

  testWidgets('a received message is deleted from its menu, then the whole '
      'conversation', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    await scene.run(() => bob.send({me.me}, 'one'));
    await scene.run(() => bob.send({me.me}, 'two'));
    await scene.until(() => me.conversations.firstOrNull?.messages.length == 2);
    final conversation = me.conversations.single;
    var removed = false;
    await scene.show(me, conversation, onRemoved: () => removed = true);

    await scene.openMessageMenu();
    await scene.pick('Delete');
    expect(
      find.text('It leaves all your devices. The others keep it.'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await scene.until(() => conversation.messages.length == 1);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);

    await scene.openMenu('Conversation actions');
    await scene.pick('Delete the conversation');
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await scene.until(() => removed);
    expect(me.conversations, isEmpty);
    expect(bob.conversations.single.messages, hasLength(2));
    await scene.close();
  });

  testWidgets('a request is accepted, and its image waits until then', (
    tester,
  ) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    await scene.run(
      () => bob.sendBytes({me.me}, Uint8List(100), mimeType: 'image/png'),
    );
    await scene.until(() => me.conversations.isNotEmpty);
    final conversation = me.conversations.single;
    // the relay his newest list names hears nothing before either
    final his = MockRelay();
    await scene.run(() async {
      await his.start();
      scene.relay.publish(
        await bob.identity.sign(
          Nip01Event(
            pubkey: bob.me,
            kind: 10002,
            tags: [
              ['r', his.url],
            ],
            content: '',
            createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 1,
          ),
        ),
      );
    });
    await scene.show(me, conversation);
    expect(find.text('Show the image'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Block'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Delete'), findsOneWidget);
    // as long as it takes once accepted, and more
    for (var i = 0; i < 30; i++) {
      await scene.run(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(his.clients, isEmpty);

    expect(find.text('name offer'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Accept'));
    await scene.until(() => find.text('Accept').evaluate().isEmpty);
    expect(me.isRequest(conversation), isFalse);
    expect(find.text('name offer'), findsOneWidget);
    await scene.until(() => his.clients.isNotEmpty);
    await scene.close();
    await tester.runAsync(his.stop);
  });

  testWidgets('a request gives the npub of its sender, and its buttons come '
      'before the microphone', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    await scene.run(() => bob.send({me.me}, 'hello'));
    await scene.until(() => me.conversations.isNotEmpty);
    final conversation = me.conversations.single;

    // without a name, the npub is the title and is not repeated
    await scene.show(me, conversation);
    expect(find.text(shortNpub(bob.me)), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await scene.show(me, conversation, metadata: _Named('Bob'));
    await tester.pumpAndSettle();
    expect(find.text('Bob'), findsOneWidget);
    expect(find.text(shortNpub(bob.me)), findsOneWidget);

    final scheme = Theme.of(tester.element(find.byType(ChatView))).colorScheme;
    Color? fillOf(String tooltip) => tester
        .widget<Material>(
          find
              .descendant(
                of: find.ancestor(
                  of: find.byTooltip(tooltip),
                  matching: find.byType(IconButton),
                ),
                matching: find.byType(Material),
              )
              .first,
        )
        .color;
    Color? colorOf(String label) => tester
        .renderObject<RenderParagraph>(find.text(label))
        .text
        .style
        ?.color;
    expect(colorOf('Delete'), scheme.error);
    expect(colorOf('Block'), scheme.primary);
    expect(fillOf('Record a voice message'), Colors.transparent);

    final middle = tester.getCenter(find.byType(TextField)).dy;
    for (final tooltip in ['Attach files', 'Emoji', 'Record a voice message']) {
      expect(
        tester.getCenter(find.byTooltip(tooltip)).dy,
        middle,
        reason: tooltip,
      );
    }

    await tester.enterText(find.byType(TextField), 'hi');
    await tester.pumpAndSettle();
    expect(fillOf('Send'), scheme.primary);
    await tester.enterText(find.byType(TextField), '');
    await tester.tap(find.widgetWithText(FilledButton, 'Accept'));
    await scene.until(() => find.text('Accept').evaluate().isEmpty);
    await tester.pumpAndSettle();
    expect(find.text(shortNpub(bob.me)), findsNothing);
    expect(fillOf('Record a voice message'), scheme.primary);
    await scene.close();
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('the server of the picture of a stranger hears nothing before '
      'the user accepts', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    final carol = await scene.someone();
    final dave = await scene.someone();
    final pictures = SilentPictures();
    String pictureOf(String name) => 'https://pictures.test/$name.png';
    MetadataFetcher named(String name) =>
        _Named(name, picture: pictureOf(name));

    await scene.run(() => bob.send({me.me}, 'hello'));
    await scene.until(() => me.conversations.isNotEmpty);
    await scene.show(me, me.conversations.single, metadata: named('Bob'));
    await tester.pumpAndSettle();
    expect(find.text('Bob'), findsOneWidget);
    expect(pictures.asked, isEmpty);

    await tester.tap(find.widgetWithText(FilledButton, 'Accept'));
    await scene.until(() => find.text('Accept').evaluate().isEmpty);
    await tester.pumpAndSettle();
    expect(pictures.asked, [pictureOf('Bob')]);

    // blocked, and nothing left of what they wrote
    await scene.run(() => carol.send({me.me}, 'buy this'));
    await scene.until(() => me.conversations.length == 2);
    unawaited(me.removeConversation(me.heldWith(carol.me)!));
    await scene.until(() => me.conversations.length == 1);
    expect(me.isStranger(carol.me), isTrue);
    me.setBlocked(carol.me, true);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BlockedScreen(chat: me, profiles: Profiles(named('Carol'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Carol'), findsOneWidget);
    expect(pictures.asked, [pictureOf('Bob')]);

    // someone the user looked for
    await scene.show(
      me,
      me.conversationWith({dave.me}),
      metadata: named('Dave'),
    );
    await tester.pumpAndSettle();
    expect(pictures.asked, [pictureOf('Bob'), pictureOf('Dave')]);
    pictures.stop();
    await scene.close();
  });

  testWidgets('an account is blocked, with or without its conversation', (
    tester,
  ) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    await scene.run(() => bob.send({me.me}, 'buy this'));
    await scene.until(() => me.conversations.isNotEmpty);
    final conversation = me.conversations.single;
    var removed = false;
    await scene.show(me, conversation, onRemoved: () => removed = true);
    expect(scene.wrapsFor(me), hasLength(1));

    await tester.tap(find.widgetWithText(TextButton, 'Block'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(me.isBlocked(bob.me), isFalse);

    // the box is not ticked: nothing is deleted unless asked
    await tester.tap(find.widgetWithText(TextButton, 'Block'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Block'));
    final unblock = find.widgetWithText(TextButton, 'Unblock');
    await scene.until(() => unblock.evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(me.isBlocked(bob.me), isTrue);
    expect(removed, isFalse);
    expect(conversation.messages, hasLength(1));
    expect(scene.wrapsFor(me), hasLength(1));

    await tester.tap(unblock);
    await scene.until(() => unblock.evaluate().isEmpty);
    expect(me.conversations, hasLength(1));

    await scene.openMenu('Conversation actions');
    await scene.pick('Block');
    await tester.tap(find.text('Also delete the conversation'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Block'));
    await scene.until(() => removed);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(me.isBlocked(bob.me), isTrue);
    expect(conversation.headers, isEmpty);
    await scene.until(() => scene.wrapsFor(me).isEmpty);

    // with nothing left to delete, nothing is asked
    me.setBlocked(bob.me, false);
    await tester.pump();
    await scene.openMenu('Conversation actions');
    await scene.pick('Block');
    expect(find.byType(AlertDialog), findsNothing);
    expect(me.isBlocked(bob.me), isTrue);
    await scene.close();
  });

  testWidgets('a report deletes the conversation when asked', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final bob = await scene.someone();
    await scene.run(() => bob.send({me.me}, 'buy this'));
    await scene.until(() => me.conversations.isNotEmpty);
    final conversation = me.conversations.single;
    var removed = false;
    await scene.show(me, conversation, onRemoved: () => removed = true);

    await scene.openMenu('Conversation actions');
    await scene.pick('Report');
    await scene.pick('Spam');
    final delete = find.text('Also delete the conversation');
    await tester.ensureVisible(delete);
    await tester.tap(delete);
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Report'));
    await scene.until(() => removed);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Account reported'), findsOneWidget);
    expect(me.isBlocked(bob.me), isTrue);
    expect(conversation.headers, isEmpty);
    await scene.until(() => scene.wrapsFor(me).isEmpty);
    await scene.until(
      () => scene.relay
          .matchingEvents(Filter(kinds: [kReportKind], authors: [me.me]))
          .isNotEmpty,
    );
    await scene.close();
  });

  testWidgets('a report names its account, however far it is scrolled', (
    tester,
  ) async {
    final scene = await _Scene.open(tester);
    tester.view.physicalSize = const Size(400, 500);
    final me = await scene.someone();
    final bob = await scene.someone();
    await scene.run(() => bob.send({me.me}, 'buy this'));
    await scene.until(() => me.conversations.isNotEmpty);
    await scene.show(me, me.conversations.single);
    await scene.openMenu('Conversation actions');
    await scene.pick('Report');

    final dialog = find.byType(AlertDialog);
    final title = find.descendant(
      of: dialog,
      matching: find.text('Report ${shortNpub(bob.me)}'),
    );
    ({bool top, bool bottom}) lines() {
      final box = tester.widget<DecoratedBox>(
        find.descendant(
          of: dialog,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is DecoratedBox &&
                widget.position == DecorationPosition.foreground &&
                widget.decoration is BoxDecoration,
          ),
        ),
      );
      final border = (box.decoration as BoxDecoration).border! as Border;
      return (
        top: border.top != BorderSide.none,
        bottom: border.bottom != BorderSide.none,
      );
    }

    expect(title.hitTestable(), findsOneWidget);
    expect(lines(), (top: false, bottom: true));

    final notice = find.textContaining('This report is public');
    final block = find.text('Also block this account');
    expect(
      tester.getBottomLeft(notice).dy,
      lessThan(tester.getTopLeft(block).dy),
    );

    await tester.ensureVisible(block);
    await tester.pumpAndSettle();
    expect(lines(), (top: true, bottom: true));

    final body = find.descendant(
      of: dialog,
      matching: find.byType(SingleChildScrollView),
    );
    await tester.drag(body, const Offset(0, -1000));
    await tester.pumpAndSettle();
    expect(title.hitTestable(), findsOneWidget);
    expect(find.text('Choose a reason').hitTestable(), findsNothing);
    expect(lines(), (top: true, bottom: false));

    // all of it fits again
    tester.view.physicalSize = const Size(400, 1200);
    await tester.pumpAndSettle();
    expect(lines(), (top: false, bottom: false));
    await scene.close();
  });

  testWidgets('a refused deletion neither blocks nor reports', (tester) async {
    final identity = MoodySigner(
      const Bip340SignerFactory().createWithNewKeyPair(),
    );
    final scene = await _Scene.open(tester);
    final me = await scene.someone(identity: identity);
    final bob = await scene.someone();
    await scene.run(() => bob.send({me.me}, 'buy this'));
    await scene.until(() => me.conversations.isNotEmpty);
    final conversation = me.conversations.single;
    await scene.show(me, conversation, onRemoved: () => fail('still there'));
    identity.refuses = true;
    final delete = find.text('Also delete the conversation');

    for (final action in ['Block', 'Report']) {
      await scene.openMenu('Conversation actions');
      await scene.pick(action);
      if (action == 'Report') await scene.pick('Spam');
      await tester.ensureVisible(delete);
      await tester.tap(delete);
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, action));
      await scene.until(
        () => find.textContaining('Not deleted').evaluate().isNotEmpty,
      );
      expect(me.isBlocked(bob.me), isFalse);
      expect(conversation.messages, hasLength(1));
      await scene.pick('Cancel');
    }
    expect(scene.relay.matchingEvents(Filter(kinds: [kReportKind])), isEmpty);
    await scene.close();
  });

  testWidgets('a voice message is recorded and sent', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final conversation = me.conversationWith({me.me});
    final recorders = <_FakeRecorder>[];
    await scene.show(
      me,
      conversation,
      newRecorder: () {
        recorders.add(_FakeRecorder());
        return recorders.last;
      },
    );

    await tester.tap(find.byTooltip('Record a voice message'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Recording'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.byTooltip('Discard the recording'));
    await tester.pump();
    expect(recorders.single.calls, ['start', 'dispose']);
    expect(find.byType(TextField), findsOneWidget);

    await tester.tap(find.byTooltip('Record a voice message'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byTooltip('Send'));
    await scene.until(() => conversation.messages.isNotEmpty);
    await tester.pump();
    expect(recorders.last.calls, ['start', 'stop', 'dispose']);
    expect(conversation.last!.file!.mimeType, 'audio/mp4');
    expect(find.text('Audio'), findsOneWidget);
    expect(find.byTooltip('Play'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await scene.close();
  });

  testWidgets('a microphone that stays closed says so', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    await scene.show(
      me,
      me.conversationWith({me.me}),
      newRecorder: () => _FakeRecorder(isAllowed: false),
    );
    await tester.tap(find.byTooltip('Record a voice message'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('no access to the microphone'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    await scene.close();
  });

  testWidgets('a file no server answers for waits above the field, until it '
      'is sent', (tester) async {
    final scene = await _Scene.open(tester);
    final me = await scene.someone();
    final conversation = me.conversationWith({me.me});
    scene.blossom.isDown = true;
    await scene.run(
      () => me.sendBytes({me.me}, Uint8List(4000), mimeType: 'application/pdf'),
    );
    await scene.show(me, conversation);
    expect(find.text('PDF, 4 kB'), findsOneWidget);
    expect(find.text('It will be sent as soon as possible.'), findsOneWidget);

    scene.blossom.isDown = false;
    await tester.tap(find.byTooltip('Try again'));
    await scene.until(() => conversation.messages.isNotEmpty);
    await tester.pumpAndSettle();
    expect(find.text('PDF, 4 kB'), findsNothing);
    expect(find.text('PDF'), findsOneWidget);
    await scene.close();
  });
}
