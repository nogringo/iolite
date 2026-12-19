import 'dart:async';
import 'dart:io';

import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/voice_recorder.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_blossom.dart';
import 'local_chat.dart';

const _server = 'https://one.blossom.test';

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
    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final scene = _Scene(tester);
    await tester.runAsync(scene.relay.start);
    return scene;
  }

  /// Someone who can be written to.
  Future<ChatService> someone() async {
    final chat = await run(() async {
      final (chat, close) = await openChat(relay, blossom: blossom);
      _closes.add(close);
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

  Future<void> show(
    ChatService chat,
    Conversation conversation, {
    VoidCallback? onRemoved,
    VoiceRecorder Function()? newRecorder,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: conversation,
            onRemoved: onRemoved,
            newRecorder: newRecorder ?? VoiceRecorder.new,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// [beside] a message, where there are several.
  Future<void> openMenu(String tooltip, {String? beside}) async {
    final button = find.byTooltip(tooltip);
    await tester.tap(
      beside == null
          ? button.last
          : find.descendant(
              of: find
                  .ancestor(of: find.text(beside), matching: find.byType(Row))
                  .first,
              matching: button,
            ),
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
    await scene.openMenu('Message actions');
    await scene.pick('Open example.com');
    expect(opened, hasLength(2));
    expect(find.text('This link could not be opened.'), findsOneWidget);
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

    await scene.openMenu('Message actions', beside: 'the answer');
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

    await scene.openMenu('Message actions');
    await scene.pick('Delete');
    expect(
      find.text(
        'It leaves your devices and your message relays. The others keep it.',
      ),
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
      () => bob.sendFile({me.me}, Uint8List(100), mimeType: 'image/png'),
    );
    await scene.until(() => me.conversations.isNotEmpty);
    final conversation = me.conversations.single;
    await scene.show(me, conversation);
    expect(find.text('Show the image'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Block'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Delete'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Accept'));
    await scene.until(() => find.text('Accept').evaluate().isEmpty);
    expect(me.isRequest(conversation), isFalse);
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
      () => me.sendFile({me.me}, Uint8List(4000), mimeType: 'application/pdf'),
    );
    await scene.show(me, conversation);
    expect(find.text('PDF, 4 kB'), findsOneWidget);
    expect(
      find.text('No file server answers. It will be sent once one does.'),
      findsOneWidget,
    );

    scene.blossom.isDown = false;
    await tester.tap(find.byTooltip('Try again'));
    await scene.until(() => conversation.messages.isNotEmpty);
    await tester.pumpAndSettle();
    expect(find.text('PDF, 4 kB'), findsNothing);
    expect(find.text('PDF'), findsOneWidget);
    await scene.close();
  });
}
