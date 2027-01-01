import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/message_times.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_call_link.dart';
import 'fake_calls.dart';
import 'local_chat.dart';
import 'trusting_relay.dart';

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('a message the user sent is edited and deleted from its menu', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    // what the taps start waits for the relay and for the timers of the test
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    final long = 'a message that is long enough to wrap ' * 4;
    await tester.runAsync(() async {
      await chat.send({chat.me}, 'kept');
      await chat.send({chat.me}, long);
    });
    final conversation = chat.conversationWith({chat.me});

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: conversation,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('Message actions'), findsNWidgets(2));

    Future<void> openMenuOf(String content) async {
      await tester.longPress(find.text(content));
      await tester.pumpAndSettle();
    }

    await openMenuOf('kept');
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.text('Edit message'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'changed');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await until(() => find.text('Edit message').evaluate().isEmpty);
    await tester.pumpAndSettle();
    expect(find.text('kept'), findsNothing);
    expect(find.text('changed'), findsOneWidget);
    expect(find.text('edited'), findsOneWidget);
    expect(conversation.messages, hasLength(2));

    await openMenuOf(long);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this message?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await until(() => conversation.messages.length == 1);
    await tester.pumpAndSettle();
    expect(find.text(long), findsNothing);
    expect(find.text('changed'), findsOneWidget);
    expect(find.text('Delete this message?'), findsNothing);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('a message gets a reaction from its menu, and loses it from the '
      'reaction', (tester) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    await tester.runAsync(() => chat.send({chat.me}, 'hello'));
    final conversation = chat.conversationWith({chat.me});
    final message = conversation.last!;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: conversation,
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.longPress(find.text('hello'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('React with 👍'));
    await until(() => chat.reactionsOf(message).isNotEmpty);
    await tester.pumpAndSettle();
    expect(find.text('👍'), findsOneWidget);
    expect(find.bySemanticsLabel('👍, 1 reaction, yours included'), findsOne);

    await tester.longPress(find.text('hello'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Remove your 👍'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    await tester.tap(find.text('👍'));
    await until(() => chat.reactionsOf(message).isEmpty);
    await tester.pumpAndSettle();
    expect(find.text('👍'), findsNothing);
    expect(find.text('hello'), findsOneWidget);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('the button of the menu of a message hides from a finger, and '
      'shows to the mouse over the message, the keyboard and a screen '
      'reader, and an empty field leaves its place to the microphone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    await tester.runAsync(() async {
      await chat.send({chat.me}, 'first');
      await chat.send({chat.me}, 'second');
    });
    final conversation = chat.conversationWith({chat.me});

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: conversation,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byTooltip('Record a voice message'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '  ');
    await tester.pump();
    expect(find.byTooltip('Send'), findsNothing);
    await tester.enterText(find.byType(TextField), 'third');
    await tester.pump();
    expect(find.byTooltip('Send'), findsOneWidget);
    expect(find.byTooltip('Record a voice message'), findsNothing);

    double menuOpacityOf(String content) => tester
        .widget<Opacity>(
          find.descendant(
            of: find
                .ancestor(of: find.text(content), matching: find.byType(Row))
                .first,
            matching: find.byType(Opacity),
          ),
        )
        .opacity;
    Finder buttonOf(String content) => find.descendant(
      of: find
          .ancestor(of: find.text(content), matching: find.byType(Row))
          .first,
      matching: find.byTooltip('Message actions'),
    );
    // a finger has the long press, and opens nothing where they would be
    expect(menuOpacityOf('first'), 0);
    expect(menuOpacityOf('second'), 0);
    await tester.tapAt(tester.getCenter(buttonOf('first')));
    await tester.pumpAndSettle();
    expect(find.text('Reply'), findsNothing);

    // a screen reader still has them
    final semantics = tester.ensureSemantics();
    await tester.pump();
    tester.semantics.tap(
      find.semantics
          .byPredicate(
            (node) => node.tooltip == 'Message actions',
            describeMatch: (_) => 'the button of the menu of a message',
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Reply'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    semantics.dispose();

    // and shows them
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    await tester.pump();
    expect(menuOpacityOf('first'), 1);
    expect(menuOpacityOf('second'), 1);
    tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    await tester.pump();
    expect(menuOpacityOf('first'), 0);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(5, 5));
    await tester.pump();
    expect(menuOpacityOf('first'), 0);
    expect(menuOpacityOf('second'), 0);

    await mouse.moveTo(tester.getCenter(find.text('first')));
    await tester.pump();
    expect(menuOpacityOf('first'), 1);
    expect(menuOpacityOf('second'), 0);

    // it stays while its menu is open, with the mouse on the menu
    Future<void> clickAt(Offset position) async {
      await mouse.moveTo(position);
      await mouse.down(position);
      await mouse.up();
      await tester.pumpAndSettle();
    }

    await clickAt(tester.getCenter(buttonOf('first')));
    await mouse.moveTo(tester.getCenter(find.text('Reply')));
    await tester.pump();
    expect(menuOpacityOf('first'), 1);
    await clickAt(const Offset(5, 5));
    expect(find.text('Reply'), findsNothing);
    expect(menuOpacityOf('first'), 0);

    // the keyboard shows the one it is on
    for (var i = 0; i < 20 && menuOpacityOf('first') == 0; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(menuOpacityOf('first'), 1);
    expect(menuOpacityOf('second'), 0);

    // a mouse that leaves the window, as macOS tells it, is still a mouse
    await mouse.removePointer();
    await tester.pump();
    expect(menuOpacityOf('second'), 0);
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('a message is answered from its menu, and the answer quotes '
      'it', (tester) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    await tester.runAsync(() => chat.send({chat.me}, 'hello'));
    final conversation = chat.conversationWith({chat.me});
    final message = conversation.last!;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: conversation,
          ),
        ),
      ),
    );
    await tester.pump();

    Future<void> startReply() async {
      await tester.longPress(find.text('hello').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reply'));
      await tester.pumpAndSettle();
    }

    await startReply();
    expect(find.text('Replying to yourself'), findsOneWidget);
    // in its bubble and above the field
    expect(find.text('hello'), findsNWidgets(2));
    await tester.tap(find.byTooltip('Cancel the reply'));
    await tester.pumpAndSettle();
    expect(find.text('Replying to yourself'), findsNothing);
    expect(find.text('hello'), findsOneWidget);

    await startReply();
    await tester.enterText(find.byType(TextField), 'hi back');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    // the screen hears of it a little later
    await until(
      () =>
          conversation.messages.length == 2 &&
          find.text('hi back').evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();
    final answer = conversation.messages.singleWhere((m) => m != message);
    expect(answer.replyTo, message.id);
    expect(find.text('Replying to yourself'), findsNothing);
    // in its bubble and at the top of the answer
    expect(find.text('hello'), findsNWidgets(2));
    expect(
      find.bySemanticsLabel(RegExp('^You, in reply to You: hello, hi back, ')),
      findsOne,
    );
    expect(tester.takeException(), isNull);

    // the quote goes with the message it shows
    unawaited(chat.deleteMessage(message));
    await until(() => find.text('hello').evaluate().isEmpty);
    await tester.pumpAndSettle();
    expect(find.text('hello'), findsNothing);
    expect(find.text('hi back'), findsOneWidget);
    expect(find.text('Original message unavailable'), findsOneWidget);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('a conversation opens at the message a search found', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        await chat.send({chat.me}, 'message $i');
      }
    });
    final conversation = chat.conversationWith({chat.me});
    final messages = conversation.messages.toList();
    expect(messages, hasLength(40));

    Future<void> openAt(ChatMessage message) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ChatView(
              chat: chat,
              profiles: Profiles(NoProfile()),
              conversation: conversation,
              target: MessageTarget(message.id),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    Finder shown(ChatMessage message) =>
        find.text(message.content).hitTestable();

    await openAt(messages[20]);
    expect(shown(messages[20]), findsOneWidget);
    expect(shown(messages[19]), findsOneWidget);
    expect(shown(messages[21]), findsNothing);
    expect(shown(messages.last), findsNothing);

    // those that came after are under it
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -150));
    await tester.pump();
    expect(shown(messages[21]), findsOneWidget);

    // few messages come before this one: those after it fill the screen
    await openAt(messages[1]);
    expect(shown(messages[0]), findsOneWidget);
    expect(shown(messages[1]), findsOneWidget);
    expect(shown(messages[5]), findsOneWidget);
    expect(shown(messages.last), findsNothing);
    expect(tester.takeException(), isNull);

    // what the user sends shows, at the end
    await tester.enterText(find.byType(TextField), 'sent');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await until(() => conversation.messages.length == 41);
    await tester.pumpAndSettle();
    expect(shown(conversation.messages.last), findsOneWidget);
    expect(shown(messages[1]), findsNothing);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('nothing is sent to someone without message relays, until they '
      'have some', (tester) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        // the app gives a relay five of these seconds to answer
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(done(), isTrue);
    }

    final bob = const Bip340SignerFactory().createWithNewKeyPair();
    final conversation = chat.conversationWith({bob.publicKey});
    final calls = fakeCallsOf(FakeCallChat(), FakeCallLinks());
    addTearDown(calls.dispose);
    await tester.runAsync(() => chat.send({bob.publicKey}, 'hello'));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: conversation,
            calls: calls,
          ),
        ),
      ),
    );
    final unreachable = find.text('You cannot write to this person for now.');
    await until(() => unreachable.evaluate().isNotEmpty);
    await until(() => find.text('Not sent').evaluate().isNotEmpty);
    expect(find.text('Try again'), findsNWidgets(2));
    expect(find.text('Write a draft'), findsOneWidget);

    await tester.tap(find.text('Details'));
    await tester.pump();
    final reason = find.textContaining('has not said where they receive');
    expect(reason, findsOneWidget);
    expect(unreachable, findsNothing);
    expect(find.text('Details'), findsNothing);
    expect(find.text('Try again'), findsNWidgets(2));

    bool sendEnabled() =>
        tester.widget<IconButton>(find.byType(IconButton).last).onPressed !=
        null;
    bool callEnabled() => tester
        .widget<PopupMenuButton<bool>>(find.byType(PopupMenuButton<bool>))
        .enabled;
    expect(callEnabled(), isFalse);
    await tester.enterText(find.byType(TextField), 'are you there?');
    await tester.pump();
    expect(sendEnabled(), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(conversation.messages, hasLength(1));
    expect(find.text('are you there?'), findsOneWidget);

    // a message that was not sent can still be deleted
    await tester.longPress(find.text('hello'));
    await tester.pumpAndSettle();
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Edit'), findsNothing);
    expect(find.byTooltip('React with 👍'), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    final list = (await tester.runAsync(
      () => bob.sign(
        Nip01Event(
          pubkey: bob.publicKey,
          kind: 10050,
          tags: [
            ['relay', relay.url],
          ],
          content: '',
        ),
      ),
    ))!;
    relay.publish(list);
    await tester.tap(find.text('Try again').last);
    await until(() => reason.evaluate().isEmpty);
    expect(unreachable, findsNothing);
    expect(find.text('Write a draft'), findsNothing);
    expect(sendEnabled(), isTrue);
    expect(callEnabled(), isTrue);
    expect(find.text('Not sent'), findsOneWidget);

    await tester.tap(find.text('Try again'));
    await until(() => chat.deliveries.of(conversation.last!.id).isEmpty);
    await tester.pumpAndSettle();
    expect(find.text('Not sent'), findsNothing);
    expect(find.text('Try again'), findsNothing);
    expect(find.text('Sent'), findsOneWidget);

    // only the last one says so
    relay.answerEvents = false;
    await tester.tap(find.byTooltip('Send'));
    final sending = find.bySemanticsLabel('Sending');
    await until(() => sending.evaluate().isNotEmpty);
    expect(conversation.messages, hasLength(2));
    expect(find.text('Sent'), findsNothing);
    relay.answerEvents = true;
    expect(
      relay.matchingEvents(Filter(kinds: const [1059], pTags: [bob.publicKey])),
      hasLength(1),
    );
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('someone with a relay list alone is written to, and the user is '
      'told what it means', (tester) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(done(), isTrue);
    }

    const signers = Bip340SignerFactory();
    final bob = signers.createWithNewKeyPair();
    await tester.runAsync(() async {
      relay.publish(
        await bob.sign(
          Nip01Event(
            pubkey: bob.publicKey,
            kind: 10002,
            tags: [
              ['r', relay.url],
            ],
            content: '',
          ),
        ),
      );
      final giftWrap = GiftWrap(
        signer: () => bob,
        eventVerifier: Bip340EventVerifier(),
        signerFactory: signers,
      );
      await chat.receive(
        await giftWrap.toGiftWrap(
          rumor: giftWrap.createRumor(
            content: 'hi',
            kind: kChatMessageKind,
            tags: [
              ['p', chat.me],
            ],
          ),
          recipientPubkey: chat.me,
        ),
      );
    });
    final conversation = chat.conversations.single;
    final calls = fakeCallsOf(FakeCallChat(), FakeCallLinks());
    addTearDown(calls.dispose);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: conversation,
            calls: calls,
          ),
        ),
      ),
    );
    await tester.pump();
    // the relays a stranger names are not asked
    final notice = find.text('This person may not see your messages.');
    expect(chat.isRequest(conversation), isTrue);
    expect(notice, findsNothing);

    await tester.tap(find.text('Accept'));
    await until(() => notice.evaluate().isNotEmpty);
    await tester.tap(find.text('Details'));
    await tester.pump();
    expect(
      find.textContaining('go to the relays of their profile'),
      findsOneWidget,
    );
    expect(find.text('Details'), findsNothing);

    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await until(
      () => relay
          .matchingEvents(Filter(kinds: const [1059], pTags: [bob.publicKey]))
          .isNotEmpty,
    );
    await until(() => find.text('Try again').evaluate().isEmpty);
    await tester.enterText(find.byType(TextField), 'are you there?');
    await tester.pump();
    expect(
      tester.widget<IconButton>(find.byType(IconButton).last).onPressed,
      isNotNull,
    );
    expect(
      tester
          .widget<PopupMenuButton<bool>>(find.byType(PopupMenuButton<bool>))
          .enabled,
      isFalse,
    );
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('a group names who gets no message, and sends to the others', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    final bob = const Bip340SignerFactory().createWithNewKeyPair();
    final carol = const Bip340SignerFactory().createWithNewKeyPair().publicKey;
    relay.publish(
      (await tester.runAsync(
        () => bob.sign(
          Nip01Event(
            pubkey: bob.publicKey,
            kind: 10050,
            tags: [
              ['relay', relay.url],
            ],
            content: '',
          ),
        ),
      ))!,
    );
    final conversation = chat.conversationWith({bob.publicKey, carol});
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: conversation,
          ),
        ),
      ),
    );
    final unreachable = find.text(
      '${shortNpub(carol)} will not receive your messages.',
    );
    await until(() => unreachable.evaluate().isNotEmpty);

    await tester.enterText(find.byType(TextField), 'hello both');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    final notSent = find.text('Not sent to ${shortNpub(carol)}');
    await until(() => notSent.evaluate().isNotEmpty);
    await until(
      () => relay
          .matchingEvents(Filter(kinds: const [1059], pTags: [bob.publicKey]))
          .isNotEmpty,
    );
    expect(find.text('hello both'), findsOneWidget);
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('a message the relays refuse says so, and what they answered', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(done(), isTrue);
    }

    final bob = const Bip340SignerFactory().createWithNewKeyPair();
    final list = (await tester.runAsync(
      () => bob.sign(
        Nip01Event(
          pubkey: bob.publicKey,
          kind: 10050,
          tags: [
            ['relay', relay.url],
          ],
          content: '',
        ),
      ),
    ))!;
    relay
      ..publish(list)
      ..rejectEventsWith = 'pow: 28 bits needed';
    final conversation = chat.conversationWith({bob.publicKey});
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: conversation,
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    final refused = find.text("Not sent: this person's servers refuse it");
    await until(() => refused.evaluate().isNotEmpty);
    expect(find.text('Not sent'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.text(relay.url), findsOneWidget);
    expect(find.text('Refused this message: 28 bits needed'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    relay.rejectEventsWith = null;
    await tester.tap(find.text('Try again'));
    await until(() => find.text('Sent').evaluate().isNotEmpty);
    expect(refused, findsNothing);
    expect(find.text('Details'), findsNothing);
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('a message that a relay refuses from a stranger leaves once the '
      'user identifies themselves', (tester) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    final his = MockRelay();
    await tester.runAsync(relay.start);
    await tester.runAsync(his.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    takeWrapsFrom(his, {chat.me});
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(done(), isTrue);
    }

    final bob = const Bip340SignerFactory().createWithNewKeyPair();
    relay.publish(
      (await tester.runAsync(
        () => bob.sign(
          Nip01Event(
            pubkey: bob.publicKey,
            kind: 10050,
            tags: [
              ['relay', his.url],
            ],
            content: '',
          ),
        ),
      ))!,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: chat.conversationWith({bob.publicKey}),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    final identify = find.text('Identify myself');
    await until(() => identify.evaluate().isNotEmpty);
    expect(tester.takeException(), isNull);

    await tester.tap(identify);
    await tester.pumpAndSettle();
    expect(find.textContaining('refused by ${his.url}'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(authenticatedOn(his), isNot(contains(chat.me)));
    expect(chat.relaysOpenTo(bob.publicKey), isEmpty);

    await tester.tap(identify);
    await tester.pumpAndSettle();
    await tester.tap(identify.last);
    await until(() => find.text('Sent').evaluate().isNotEmpty);
    expect(identify, findsNothing);
    expect(his.events, hasLength(1));

    takeWrapsFrom(his, const {});
    await tester.enterText(find.byType(TextField), 'and now?');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await until(() => find.text('Details').evaluate().isNotEmpty);
    expect(identify, findsNothing);
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('This server knows who is writing'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
    await tester.runAsync(his.stop);
  });

  testWidgets('a message to relays that do not answer says so, and what the '
      'user can do', (tester) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    final gone = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(
      () => openChat(relay, retriesQuickly: true),
    ))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 400 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(done(), isTrue);
    }

    final bob = const Bip340SignerFactory().createWithNewKeyPair();
    relay.publish(
      (await tester.runAsync(
        () => bob.sign(
          Nip01Event(
            pubkey: bob.publicKey,
            kind: 10050,
            tags: [
              ['relay', gone.url],
            ],
            content: '',
          ),
        ),
      ))!,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: chat.conversationWith({bob.publicKey}),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    final unanswered = find.text(
      "Waiting to be sent: this person's servers do not answer",
    );
    await until(() => unanswered.evaluate().isNotEmpty);
    expect(find.text('Try again'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.text('Waiting to be sent'), findsOneWidget);
    expect(find.text(gone.url), findsOneWidget);
    expect(find.text('Does not answer'), findsOneWidget);
    expect(
      find.textContaining('contact this person some other way'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('a group names those whose relays refuse a message', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(done(), isTrue);
    }

    const signers = Bip340SignerFactory();
    final others = [
      signers.createWithNewKeyPair(),
      signers.createWithNewKeyPair(),
    ];
    await tester.runAsync(() async {
      for (final other in others) {
        relay.publish(
          await other.sign(
            Nip01Event(
              pubkey: other.publicKey,
              kind: 10050,
              tags: [
                ['relay', relay.url],
              ],
              content: '',
            ),
          ),
        );
      }
    });
    relay.rejectEventsWith = 'blocked: not today';
    final conversation = chat.conversationWith({
      for (final other in others) other.publicKey,
    });
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: conversation,
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'hello both');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    final names = [for (final other in others) shortNpub(other.publicKey)];
    await until(
      () => find
          .textContaining('their servers refuse it')
          .evaluate()
          .map((element) => (element.widget as Text).data!)
          .any((text) => names.every(text.contains)),
    );

    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    for (final name in names) {
      expect(
        find.descendant(of: dialog, matching: find.text(name)),
        findsOneWidget,
      );
    }
    expect(find.text('Refused this message: not today'), findsNWidgets(2));
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('the last note to oneself says whether it is kept elsewhere', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(done(), isTrue);
    }

    final conversation = chat.conversationWith({chat.me});
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: conversation,
          ),
        ),
      ),
    );
    Future<void> write(String note) async {
      await tester.enterText(find.byType(TextField), note);
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
    }

    final saved = find.text('Saved');
    final onlyHere = find.text('On this device only');
    final tryAgain = find.text('Try again');
    await write('milk');
    await until(() => saved.evaluate().isNotEmpty);
    expect(find.text('Sent'), findsNothing);

    relay.rejectEventsWith = 'blocked: not today';
    await write('bread');
    await until(() => onlyHere.evaluate().isNotEmpty);
    expect(conversation.messages, hasLength(2));
    expect(saved, findsNothing);
    expect(find.text('Not sent'), findsNothing);

    relay.rejectEventsWith = null;
    await tester.tap(tryAgain);
    await until(() => saved.evaluate().isNotEmpty);
    expect(onlyHere, findsNothing);
    expect(tryAgain, findsNothing);
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('a Cashu token someone sends is a card, which its menu copies '
      'too', (tester) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );

    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final bob = const Bip340SignerFactory().createWithNewKeyPair();
    // 1 sat of https://mint.example.com, for nobody to claim
    const token =
        'cashuBo2FteBhodHRwczovL21pbnQuZXhhbXBsZS5jb21hdWNzYXRhdIGiYWlCAAFhcIGi'
        'YWEBYXNmc2VjcmV0';
    await tester.runAsync(() async {
      final giftWrap = GiftWrap(
        signer: () => bob,
        eventVerifier: Bip340EventVerifier(),
        signerFactory: const Bip340SignerFactory(),
      );
      await chat.receive(
        await giftWrap.toGiftWrap(
          rumor: Nip01Event(
            pubkey: bob.publicKey,
            kind: 14,
            tags: [
              ['p', chat.me],
            ],
            content: 'for the coffee:\n$token',
            createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
          ),
          recipientPubkey: chat.me,
        ),
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: chat.conversations.single,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('for the coffee:'), findsOneWidget);
    expect(find.text('1 sat'), findsOneWidget);
    expect(find.textContaining('cashuB'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp('for the coffee:\nCashu token, 1 sat')),
      findsOneWidget,
    );

    await tester.longPress(find.text('for the coffee:'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy the token of 1 sat'));
    await tester.pumpAndSettle();
    expect(copied, token);
    expect(tester.takeException(), isNull);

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
  });

  testWidgets('the menu of a Cashu token asks its mint whether it was claimed, '
      'and the message says it from then on', (tester) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    var state = 'UNSPENT';
    final asked = <Uri>[];
    final (chat, close) = (await tester.runAsync(
      () => openChat(
        relay,
        httpClient: MockClient((request) async {
          asked.add(request.url);
          final {'Ys': List<dynamic> points} =
              jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'states': [
                for (final point in points) {'Y': point, 'state': state},
              ],
            }),
            200,
          );
        }),
      ),
    ))!;
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done(), isTrue);
    }

    // 1 sat of https://mint.example.com, for nobody to claim
    const token =
        'cashuBo2FteBhodHRwczovL21pbnQuZXhhbXBsZS5jb21hdWNzYXRhdIGiYWlCAAFhcIGi'
        'YWEBYXNmc2VjcmV0';
    await tester.runAsync(() => chat.send({chat.me}, 'coffee: $token'));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: chat.conversationWith({chat.me}),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('1 sat'), findsOneWidget);
    expect(asked, isEmpty);

    await tester.tap(find.text('Check'));
    await until(
      () => find.textContaining('Not claimed yet at').evaluate().isNotEmpty,
    );
    expect(asked, [Uri.parse('https://mint.example.com/v1/checkstate')]);

    state = 'SPENT';
    await tester.longPress(find.text('coffee:'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Check the token of 1 sat'));
    await until(() => find.text('Already claimed').evaluate().isNotEmpty);
    expect(find.text('Check'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp('Cashu token, 1 sat, Already claimed')),
      findsOneWidget,
    );
    await tester.longPress(find.text('coffee:'));
    await tester.pumpAndSettle();
    expect(find.text('Copy the token of 1 sat'), findsOneWidget);
    expect(find.text('Check the token of 1 sat'), findsNothing);
    expect(tester.takeException(), isNull);

    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(() => closed);
    await tester.runAsync(relay.stop);
  });

  testWidgets('what comes while the app is out of sight stays unread', (
    tester,
  ) async {
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final bob = const Bip340SignerFactory().createWithNewKeyPair();
    Future<void> receive(String text, {required int ago}) async {
      final giftWrap = GiftWrap(
        signer: () => bob,
        eventVerifier: Bip340EventVerifier(),
        signerFactory: const Bip340SignerFactory(),
      );
      await chat.receive(
        await giftWrap.toGiftWrap(
          rumor: Nip01Event(
            pubkey: bob.publicKey,
            kind: 14,
            tags: [
              ['p', chat.me],
            ],
            content: text,
            createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 - ago,
          ),
          recipientPubkey: chat.me,
        ),
      );
      // the chat tells its listeners 50 ms later
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }

    await tester.runAsync(() => receive('seen', ago: 60));
    final conversation = chat.conversations.single;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: conversation,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(chat.unreadOf(conversation), 0);

    final binding = tester.binding;
    binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
      ..handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.runAsync(() => receive('missed', ago: 30));
    expect(chat.unreadOf(conversation), 1);

    binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(chat.unreadOf(conversation), 0);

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
  });

  testWidgets('a message from a clock behind draws no line for its day', (
    tester,
  ) async {
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final bob = const Bip340SignerFactory().createWithNewKeyPair();
    final giftWrap = GiftWrap(
      signer: () => bob,
      eventVerifier: Bip340EventVerifier(),
      signerFactory: const Bip340SignerFactory(),
    );
    Nip01Event fromBob(String text, int createdAt, [String? after]) =>
        Nip01Event(
          pubkey: bob.publicKey,
          kind: 14,
          tags: [
            ['p', chat.me],
            if (after != null) ['after', after],
          ],
          content: text,
          createdAt: createdAt,
        );
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final behind = now - 2 * 86400;
    final first = fromBob('sent today', now);
    await tester.runAsync(() async {
      for (final rumor in [first, fromBob('two days late', behind, first.id)]) {
        await chat.receive(
          await giftWrap.toGiftWrap(rumor: rumor, recipientPubkey: chat.me),
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: chat.conversations.single,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Today'), findsOneWidget);
    final late = formatDay(tester.element(find.byType(ChatView)), behind);
    expect(find.text(late), findsNothing);
    expect(
      tester.getTopLeft(find.text('two days late')).dy,
      greaterThan(tester.getTopLeft(find.text('sent today')).dy),
    );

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
  });

  testWidgets('the bubbles of one sender part when time went by', (
    tester,
  ) async {
    HttpOverrides.global = null;
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final bob = const Bip340SignerFactory().createWithNewKeyPair();
    final giftWrap = GiftWrap(
      signer: () => bob,
      eventVerifier: Bip340EventVerifier(),
      signerFactory: const Bip340SignerFactory(),
    );
    final now = DateTime.now();
    final noon = DateTime(now.year, now.month, now.day - 1, 12);
    await tester.runAsync(() async {
      for (final minute in [0, 4, 8, 59]) {
        final rumor = Nip01Event(
          pubkey: bob.publicKey,
          kind: 14,
          tags: [
            ['p', chat.me],
          ],
          content: 'minute $minute',
          createdAt: noon.millisecondsSinceEpoch ~/ 1000 + minute * 60,
        );
        await chat.receive(
          await giftWrap.toGiftWrap(rumor: rumor, recipientPubkey: chat.me),
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
      chat.markRead(chat.conversations.single);
    });

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatView(
            chat: chat,
            profiles: Profiles(NoProfile()),
            conversation: chat.conversations.single,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    double topOf(int minute) =>
        tester.getTopLeft(find.text('minute $minute')).dy;
    final joined = topOf(4) - topOf(0);
    expect(topOf(8) - topOf(4), joined);
    expect(topOf(59) - topOf(8), greaterThan(joined));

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
  });
}
