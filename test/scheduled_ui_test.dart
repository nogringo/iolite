import 'dart:async';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/config.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/file_widgets.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/scheduled_messages.dart';
import 'package:iolite/src/ui/scheduler_dialog.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_blossom.dart';
import 'fake_scheduler.dart';
import 'local_chat.dart';

const _factory = Bip340SignerFactory();

void main() {
  late MockRelay relay;
  late FakeScheduler scheduler;
  late FakeBlossom blossom;
  late ChatService chat;
  late Conversation conversation;
  late Future<void> Function() close;

  // what the taps start waits for the relay and for the timers of the test
  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(done(), isTrue);
  }

  Future<void> open(WidgetTester tester, {Locale? locale}) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relays are on this machine: a widget test refuses every connection
    HttpOverrides.global = null;
    final bob = _factory.createWithNewKeyPair();
    await tester.runAsync(() async {
      relay = MockRelay();
      await relay.start(
        events: [
          await bob.sign(
            Nip01Event(
              pubkey: bob.publicKey,
              kind: 10050,
              tags: [
                ['relay', relay.url],
              ],
              content: '',
            ),
          ),
        ],
      );
      scheduler = FakeScheduler(relay);
      blossom = FakeBlossom(['https://one.blossom.test']);
      await scheduler.start();
      (chat, close) = await openChat(
        relay,
        blossom: blossom,
        scheduler: scheduler.address,
      );
      await chat.start();
    });
    conversation = chat.conversationWith({bob.publicKey});
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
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
  }

  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    await until(tester, () => closed);
    await tester.runAsync(scheduler.stop);
    await tester.runAsync(relay.stop);
    // the sockets opened by a tap stop their pings once they heard the end
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  String typed(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  testWidgets('a message is scheduled, then changed', (tester) async {
    await open(tester);
    expect(find.byTooltip('Send later'), findsNothing);
    await tester.enterText(find.byType(TextField), 'happy birthday');
    await tester.pump();
    await tester.tap(find.byTooltip('Send later'));
    await tester.pumpAndSettle();
    expect(find.text('9:00 AM'), findsOneWidget);

    await tester.tap(find.text('Time'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('PM'));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('9:00 PM'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Schedule'));
    await until(tester, () => find.byType(ScheduleDialog).evaluate().isEmpty);
    await tester.pumpAndSettle();
    final now = DateTime.now();
    final at = DateTime(now.year, now.month, now.day + 1, 21);
    expect(
      chat.scheduledIn(conversation).single.at,
      at.millisecondsSinceEpoch ~/ 1000,
    );
    expect(typed(tester), isEmpty);
    expect(chat.draft(conversation.id), isEmpty);
    expect(find.text('No messages yet.'), findsOneWidget);
    expect(find.textContaining('at 9:00 PM'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'and one more thing');
    await tester.tap(find.byType(ScheduledBar));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Message actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await until(tester, () => typed(tester).startsWith('happy'));
    await tester.pumpAndSettle();
    expect(find.byType(ScheduledDialog), findsNothing);
    expect(find.byType(ScheduledBar), findsNothing);
    expect(typed(tester), 'happy birthday\n\nand one more thing');
    expect(scheduler.jobs.single.status, 'cancelled');

    await tester.tap(find.byTooltip('Send later'));
    await tester.pumpAndSettle();
    expect(find.text('9:00 PM'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await end(tester);
  });

  testWidgets('the text stays when the scheduler does not answer', (
    tester,
  ) async {
    await open(tester, locale: const Locale('fr'));
    await tester.runAsync(scheduler.relay.stop);
    await tester.enterText(find.byType(TextField), 'plus tard');
    await tester.pump();
    await tester.tap(find.byTooltip('Envoyer plus tard'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Programmer'));
    await until(
      tester,
      () => find
          .textContaining("n'a pas pu être programmé")
          .evaluate()
          .isNotEmpty,
    );
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(typed(tester), 'plus tard');
    expect(find.byType(ScheduledBar), findsNothing);
    await end(tester);
  });

  testWidgets('a scheduled message is deleted, or said to be gone already', (
    tester,
  ) async {
    await open(tester);
    final others = conversation.othersThan(chat.me);
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    for (final (hours, content) in ['first', 'second'].indexed) {
      final at = tomorrow.add(Duration(hours: hours));
      unawaited(chat.schedule(others, content, at: at));
      await until(
        tester,
        () => chat.scheduledIn(conversation).length == hours + 1,
      );
    }
    await until(tester, () => scheduler.jobs.length == 2);
    await until(
      tester,
      () => find.text('2 scheduled messages').evaluate().isNotEmpty,
    );
    await tester.tap(find.byType(ScheduledBar));
    await tester.pumpAndSettle();

    Future<void> delete(String content) async {
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(ListTile, content),
          matching: find.byTooltip('Message actions'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pump();
    }

    await delete('first');
    await until(
      tester,
      () => find.widgetWithText(ListTile, 'first').evaluate().isEmpty,
    );
    expect(chat.scheduledIn(conversation), hasLength(1));

    scheduler.isMute = true;
    await tester.runAsync(() => scheduler.publish(scheduler.jobs.last));
    scheduler.isMute = false;
    await delete('second');
    await until(
      tester,
      () => find.textContaining('Too late to cancel').evaluate().isNotEmpty,
    );
    await until(tester, () => conversation.messages.isNotEmpty);
    await tester.pumpAndSettle();
    expect(find.byType(ScheduledDialog), findsNothing);
    expect(find.text('second'), findsOneWidget);
    await end(tester);
  });

  testWidgets('a file is scheduled with the text under it, then changed', (
    tester,
  ) async {
    await open(tester);
    final folder = Directory.systemTemp.createTempSync('iolite');
    addTearDown(() => folder.deleteSync(recursive: true));
    final pdf = File('${folder.path}/contract.pdf')
      ..writeAsBytesSync([1, 2, 3]);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('pasteboard'),
      (call) async => call.method == 'files' ? [pdf.path] : null,
    );

    await tester.enterText(find.byType(TextField), 'to sign');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    await until(tester, () => find.byType(AttachmentBar).evaluate().isNotEmpty);

    Future<void> schedule() async {
      await tester.tap(find.byTooltip('Send later'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Schedule'));
    }

    blossom.isDown = true;
    await schedule();
    await until(
      tester,
      () => find.textContaining('could not be sent').evaluate().isNotEmpty,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(AttachmentBar), findsOneWidget);
    expect(typed(tester), 'to sign');

    blossom.isDown = false;
    await schedule();
    await until(tester, () => find.byType(ScheduleDialog).evaluate().isEmpty);
    expect(find.byType(AttachmentBar), findsNothing);
    expect(typed(tester), isEmpty);
    final [file, text] = chat.scheduledIn(conversation);
    expect(file.message.file!.mimeType, 'application/pdf');
    expect(text.message.content, 'to sign');
    expect(text.at, file.at + 1);
    await until(
      tester,
      () => find.text('2 scheduled messages').evaluate().isNotEmpty,
    );
    expect(find.text('PDF'), findsOneWidget);

    await tester.tap(find.byType(ScheduledBar));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.widgetWithText(ListTile, 'PDF'),
        matching: find.byTooltip('Message actions'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await until(tester, () => find.byType(AttachmentBar).evaluate().isNotEmpty);
    expect(chat.scheduledIn(conversation).single.id, text.id);
    expect(typed(tester), isEmpty);
    await until(
      tester,
      () => blossom.blobs.values.every((blobs) => blobs.isEmpty),
    );
    await end(tester);
  });

  testWidgets('a second scheduler is picked, and does not take the message', (
    tester,
  ) async {
    await open(tester);
    final other = FakeScheduler(relay);
    await tester.runAsync(() async {
      await other.start();
      await other.announce(relay, 'Other');
    });
    void pick() => unawaited(
      showSchedulersDialog(tester.element(find.byType(ChatView)), chat),
    );
    pick();
    await until(tester, () => find.text('Other').evaluate().isNotEmpty);
    expect(find.textContaining('Proposed by iolite'), findsOneWidget);

    Future<void> type(String address) async {
      final field = find.widgetWithText(
        TextField,
        'Another one (npub or nprofile)',
      );
      await tester.ensureVisible(field);
      await tester.enterText(field, address);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
    }

    final opened = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher'),
      (call) async {
        opened.add((call.arguments as Map)['url']);
        return true;
      },
    );
    await tester.tap(find.text('Host your own'));
    await tester.pump();
    expect(opened, [schedulerGuide]);

    await type('not an address');
    expect(find.textContaining('neither an npub'), findsOneWidget);

    await tester.ensureVisible(find.text('Other'));
    await tester.tap(find.text('Other'));
    await until(tester, () => chat.schedulers.length == 2);
    await until(
      tester,
      () => find.byType(CircularProgressIndicator).evaluate().isEmpty,
    );
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(schedulerNames(chat, chat.schedulers), '127.0.0.1, Other');

    other.refusal = 'no room left';
    await tester.enterText(find.byType(TextField), 'later');
    await tester.pump();
    await tester.tap(find.byTooltip('Send later'));
    await tester.pumpAndSettle();
    expect(
      find.text('It will go out even if your devices are off.'),
      findsOneWidget,
    );
    expect(find.textContaining('cheduler'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Schedule'));
    await until(tester, () => find.byType(ScheduleDialog).evaluate().isEmpty);
    expect(find.text('Scheduled, but Other did not take it.'), findsOneWidget);
    expect(scheduler.jobs, hasLength(1));
    // the try, then the message
    expect(other.jobs, hasLength(2));

    // the last one cannot be unchecked
    pick();
    await tester.pumpAndSettle();
    Future<void> toggle(Finder scheduler) async {
      await tester.ensureVisible(scheduler);
      await tester.tap(scheduler);
    }

    await toggle(find.textContaining('Proposed by iolite'));
    await tester.pumpAndSettle();
    expect(chat.schedulers, [other.address]);
    await toggle(find.widgetWithText(CheckboxListTile, 'Other'));
    await tester.pumpAndSettle();
    expect(chat.schedulers, [other.address]);
    await toggle(find.textContaining('Proposed by iolite'));
    await until(tester, () => chat.schedulers.length == 2);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await end(tester);
    await tester.runAsync(other.stop);
  });
}
