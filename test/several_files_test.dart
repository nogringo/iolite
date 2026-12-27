import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:android_file_picker/android_file_picker.dart';
import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/storage/asked_files.dart';
import 'package:iolite/src/ui/chat_view.dart';
import 'package:iolite/src/ui/file_widgets.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/scheduled_messages.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_blossom.dart';
import 'fake_camera.dart';
import 'fake_picker.dart';
import 'fake_scheduler.dart';
import 'local_chat.dart';

const _factory = Bip340SignerFactory();
const _server = 'https://one.blossom.test';

void main() {
  late MockRelay relay;
  late FakeScheduler scheduler;
  late FakeBlossom blossom;
  late ChatService chat;
  late Conversation conversation;
  late Future<void> Function() close;
  late Directory folder;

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

  Future<void> show(WidgetTester tester) async {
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
  }

  Future<void> open(WidgetTester tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    folder = Directory.systemTemp.createTempSync('given');
    tester.view.physicalSize = const Size(400, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // the relay is on this machine: a widget test refuses every connection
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
      blossom = FakeBlossom([_server]);
      await scheduler.start();
      (chat, close) = await openChat(
        relay,
        blossom: blossom,
        scheduler: scheduler.address,
      );
      await chat.start();
    });
    conversation = chat.conversationWith({bob.publicKey});
    await show(tester);
  }

  Future<void> end(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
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
    folder.deleteSync(recursive: true);
  }

  /// A file that holds [length] bytes.
  String write(String name, {int length = 100}) =>
      (File('${folder.path}/$name')..writeAsBytesSync(Uint8List(length))).path;

  Future<void> paste(WidgetTester tester, List<String> paths) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('pasteboard'),
      (call) async => call.method == 'files' ? paths : null,
    );
    await tester.tap(find.byType(TextField));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
  }

  /// The plugin tells what the user does with files over the window.
  Future<void> drag(WidgetTester tester, String method, Object? arguments) =>
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'desktop_drop',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall(method, arguments),
        ),
        (_) {},
      );

  Future<void> drop(
    WidgetTester tester,
    List<String> paths, {
    bool fromPromise = false,
  }) async {
    await drag(tester, 'entered', [200.0, 300.0]);
    await tester.pump();
    await drag(tester, 'performOperation_macos', [
      for (final path in paths)
        {
          'path': path,
          'isDirectory': FileSystemEntity.isDirectorySync(path),
          'fromPromise': fromPromise,
        },
    ]);
  }

  /// The names of the files that wait to be sent.
  List<String> waiting(WidgetTester tester) => [
    for (final bar in tester.widgetList<AttachmentBar>(
      find.byType(AttachmentBar),
    ))
      bar.attachment.name,
  ];

  String typed(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  /// The size in clear of each file sent, and each text.
  List<Object> sent() => [
    for (final message in conversation.messages)
      message.file == null ? message.content : message.file!.size! - 16,
  ];

  testWidgets('several files go out in order, then the text, and the first '
      'answers', (tester) async {
    await open(tester);
    await tester.runAsync(
      () => chat.send(conversation.othersThan(chat.me), 'question'),
    );
    final question = conversation.last!;
    final actions = find.byTooltip('Message actions');
    await until(tester, () => actions.evaluate().isNotEmpty);
    await tester.longPress(find.text('question'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reply'));
    await tester.pumpAndSettle();

    await paste(tester, [
      for (var i = 1; i <= 5; i++) write('$i.pdf', length: 100 * i),
    ]);
    await until(tester, () => waiting(tester).length == 5);
    expect(waiting(tester), ['1.pdf', '2.pdf', '3.pdf', '4.pdf', '5.pdf']);
    await tester.ensureVisible(find.text('4.pdf'));
    await tester.tap(find.byTooltip('Remove the file').at(3));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'as agreed');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await until(tester, () => conversation.messages.length == 6);

    expect(sent(), ['question', 100, 200, 300, 500, 'as agreed']);
    expect(waiting(tester), isEmpty);
    expect(typed(tester), isEmpty);
    expect(
      [for (final message in conversation.messages) chat.repliedTo(message)],
      [null, question, null, null, null, null],
    );
    await end(tester);
  });

  testWidgets('one refused in the middle stays with those after it', (
    tester,
  ) async {
    await open(tester);
    blossom.maxUpload = 1000;
    await paste(tester, [
      write('1.pdf'),
      write('film.pdf', length: 5000),
      write('3.pdf', length: 300),
    ]);
    await until(tester, () => waiting(tester).length == 3);
    await tester.enterText(find.byType(TextField), 'the text');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await until(
      tester,
      () => find
          .textContaining('film.pdf: This file is too large')
          .evaluate()
          .isNotEmpty,
    );
    expect(sent(), [100]);
    expect(waiting(tester), ['film.pdf', '3.pdf']);
    expect(typed(tester), 'the text');

    blossom.maxUpload = null;
    await tester.tap(find.byTooltip('Send'));
    await until(tester, () => conversation.messages.length == 4);
    expect(sent(), [100, 5000, 300, 'the text']);
    expect(find.textContaining('film.pdf'), findsNothing);
    await end(tester);
  });

  testWidgets('those left go out once the user left, and one refused then '
      'waits in the conversation', (tester) async {
    await open(tester);
    blossom
      ..maxUpload = 1000
      ..holding = Completer();
    await paste(tester, [
      write('1.pdf'),
      write('film.pdf', length: 5000),
      write('3.pdf', length: 300),
    ]);
    await until(tester, () => waiting(tester).length == 3);
    await tester.tap(find.byTooltip('Send'));
    await until(tester, () => blossom.requests.any((r) => r.startsWith('PUT')));
    await tester.pumpWidget(const SizedBox());
    blossom.holding!.complete();
    await until(tester, () => conversation.messages.length == 2);
    expect(sent(), [100, 300]);

    await show(tester);
    expect(find.text('PDF, 5 kB'), findsOneWidget);
    expect(find.textContaining('This file is too large'), findsOneWidget);
    blossom.maxUpload = null;
    await tester.tap(find.byTooltip('Try again'));
    await until(tester, () => conversation.messages.length == 3);
    await end(tester);
  });

  testWidgets('a problem names its file, and no more than ten wait', (
    tester,
  ) async {
    await open(tester);
    final film = write('film.mkv');
    File(film).openSync(mode: FileMode.append)
      ..truncateSync(kMaxFileBytes + 1)
      ..closeSync();
    await paste(tester, [film, for (var i = 1; i <= 11; i++) write('$i.pdf')]);
    await until(tester, () => waiting(tester).length == 9);
    await until(
      tester,
      () => find
          .text(
            'film.mkv: This file is over 100 MB.\n'
            'No more than 10 files at a time.',
          )
          .evaluate()
          .isNotEmpty,
    );
    expect(waiting(tester).last, '9.pdf');
    await end(tester);
  });

  testWidgets('files left with the scheduler keep their order after a try '
      'that failed', (tester) async {
    await open(tester);
    blossom.maxUpload = 1000;
    await paste(tester, [
      write('1.pdf'),
      write('film.pdf', length: 5000),
      write('3.pdf', length: 300),
    ]);
    await until(tester, () => waiting(tester).length == 3);
    await tester.enterText(find.byType(TextField), 'the text');
    await tester.pump();

    Future<void> schedule() async {
      await tester.tap(find.byTooltip('Send later'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Schedule'));
    }

    await schedule();
    await until(
      tester,
      () => find.textContaining('This file is too large').evaluate().isNotEmpty,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(waiting(tester), ['film.pdf', '3.pdf']);

    blossom.maxUpload = null;
    await schedule();
    await until(tester, () => find.byType(ScheduleDialog).evaluate().isEmpty);
    final entries = chat.scheduledIn(conversation);
    expect(
      [for (final entry in entries) entry.message.file?.size],
      [116, 5016, 316, null],
    );
    final first = entries.first.at;
    expect([for (final entry in entries) entry.at - first], [0, 1, 2, 3]);
    await end(tester);
  });

  testWidgets('files dropped on the conversation join the field, and a folder '
      'does not', (tester) async {
    await open(tester);
    await drag(tester, 'entered', [200.0, 300.0]);
    await tester.pump();
    expect(find.text('Drop the files here to attach them'), findsOneWidget);
    await drag(tester, 'exited', null);
    await tester.pump();
    expect(find.text('Drop the files here to attach them'), findsNothing);

    final photos = Directory('${folder.path}/photos')..createSync();
    final kept = write('1.pdf');
    await drop(tester, [kept, photos.path, write('2.pdf')]);
    await until(tester, () => waiting(tester).length == 2);
    await tester.pump();
    expect(find.text('photos: A folder cannot be sent.'), findsOneWidget);
    expect(find.text('Drop the files here to attach them'), findsNothing);
    expect(File(kept).existsSync(), isTrue);

    // what macOS wrote for the drop leaves with it
    final promised = File('${folder.path}/drop/3.pdf')
      ..createSync(recursive: true);
    await drop(tester, [promised.path], fromPromise: true);
    await until(tester, () => waiting(tester).length == 3);
    await until(tester, () => !promised.parent.existsSync());

    await tester.enterText(find.byType(TextField), 'text');
    await tester.pump();
    await tester.tap(find.byTooltip('Send later'));
    await tester.pumpAndSettle();
    await drop(tester, [write('4.pdf')]);
    await tester.pump();
    expect(find.text('Drop the files here to attach them'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(waiting(tester), ['1.pdf', '2.pdf', '3.pdf']);
    await end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  group('the screens of the system', () {
    late FakeCamera camera;
    late FakePicker picker;

    setUp(() {
      final cameraBefore = ImagePickerPlatform.instance;
      final pickerBefore = FilePickerPlatform.instance;
      ImagePickerPlatform.instance = camera = FakeCamera();
      FilePickerPlatform.instance = picker = FakePicker();
      addTearDown(() {
        ImagePickerPlatform.instance = cameraBefore;
        FilePickerPlatform.instance = pickerBefore;
      });
    });

    XFile photo() => XFile(
      (File('${folder.path}/taken.jpg')..writeAsBytesSync(
            File('test/fixtures/photo.jpg').readAsBytesSync(),
          ))
          .path,
    );

    Future<void> choose(WidgetTester tester, String source) async {
      await tester.tap(find.byTooltip('Attach files'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(source));
      await tester.pump();
    }

    Future<Set<String>> askedFor(WidgetTester tester) async {
      final purpose = await tester.runAsync(chat.store.asked.read);
      return (purpose! as ForConversation).others;
    }

    Future<void> openCamera(WidgetTester tester) => choose(tester, 'Camera');

    /// Android ends the activity while the picker is open, then makes another.
    Future<void> endActivity(WidgetTester tester) async {
      await until(tester, () => picker.asked != null);
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }

    testWidgets('give the files the user picks', (tester) async {
      await open(tester);
      picker.answer = [write('1.pdf'), write('2.pdf')];
      await choose(tester, 'Files');
      await until(tester, () => waiting(tester).length == 2);
      expect(picker.asked, FileType.any);
      expect(await tester.runAsync(chat.store.asked.read), isNull);

      picker.answer = [write('3.pdf')];
      await choose(tester, 'Photos and videos');
      await until(tester, () => waiting(tester).length == 3);
      expect(waiting(tester), ['1.pdf', '2.pdf', '3.pdf']);
      expect(picker.asked, FileType.media);
      await end(tester);
    });

    testWidgets('give the files picked when Android ended the activity', (
      tester,
    ) async {
      await open(tester);
      picker.open = Completer();
      await choose(tester, 'Photos and videos');
      await endActivity(tester);
      expect(await askedFor(tester), conversation.othersThan(chat.me));
      picker.lost = LostFilePickerResult(
        files: FakePicker.files([write('1.pdf'), write('2.pdf')]),
      );
      await until(tester, () => waiting(tester).length == 2);
      expect(waiting(tester), ['1.pdf', '2.pdf']);
      expect(await tester.runAsync(chat.store.asked.read), isNull);
      await end(tester);
    });

    testWidgets('say why the files picked meanwhile are not there', (
      tester,
    ) async {
      await open(tester);
      picker.open = Completer();
      await choose(tester, 'Files');
      await endActivity(tester);
      picker.lost = LostFilePickerResult(
        exception: PlatformException(code: 'unknown_path'),
      );
      await until(
        tester,
        () => find.textContaining('could not be read').evaluate().isNotEmpty,
      );
      expect(waiting(tester), isEmpty);
      await end(tester);
    });

    testWidgets('do not give what was picked before for something else', (
      tester,
    ) async {
      await open(tester);
      picker
        ..lost = LostFilePickerResult(
          files: FakePicker.files([write('profile.jpg')]),
        )
        ..open = Completer();
      await choose(tester, 'Files');
      await endActivity(tester);
      // the user picks nothing
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(waiting(tester), isEmpty);
      expect(picker.lost, isNull);
      await end(tester);
    });

    testWidgets(
      'take a photo, sent without its place or its date',
      (tester) async {
        await open(tester);
        final taken = photo();
        camera.answer = taken;
        await openCamera(tester);
        await until(tester, () => waiting(tester).length == 1);
        expect(waiting(tester), ['photo.jpg']);
        expect(File(taken.path).existsSync(), isFalse);
        expect(await tester.runAsync(chat.store.asked.read), isNull);

        await tester.tap(find.byTooltip('Send'));
        await until(tester, () => conversation.messages.isNotEmpty);
        final message = conversation.last!;
        expect(message.file!.mimeType, 'image/jpeg');
        await until(tester, () => chat.openedFile(message) != null);
        final bytes = (await tester.runAsync(chat.openedFile(message)!.read))!;
        expect(latin1.decode(bytes), isNot(contains('Canon')));
        await end(tester);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );

    testWidgets('say when the camera may not be used', (tester) async {
      await open(tester);
      camera.answer = PlatformException(code: 'camera_access_denied');
      await openCamera(tester);
      await until(
        tester,
        () => find.textContaining('not use the camera').evaluate().isNotEmpty,
      );
      camera.answer = null;
      await openCamera(tester);
      await until(
        tester,
        () => find.textContaining('not use the camera').evaluate().isEmpty,
      );
      expect(waiting(tester), isEmpty);
      await end(tester);
    });

    testWidgets('give the photo taken when Android ended the activity', (
      tester,
    ) async {
      await open(tester);
      camera.open = Completer();
      await openCamera(tester);
      await until(tester, () => camera.open != null);
      expect(await askedFor(tester), conversation.othersThan(chat.me));

      void become(AppLifecycleState state) =>
          tester.binding.handleAppLifecycleStateChanged(state);
      become(AppLifecycleState.inactive);
      become(AppLifecycleState.resumed);
      // not there yet
      await tester.pump(const Duration(milliseconds: 100));
      camera.lost = photo();
      await until(tester, () => waiting(tester).length == 1);
      expect(await tester.runAsync(chat.store.asked.read), isNull);
      await end(tester);
    });
  });
}
