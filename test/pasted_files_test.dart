import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/ui/file_widgets.dart';
import 'package:iolite/src/ui/pasted_files.dart';
import 'package:material_ui/material_ui.dart';

const _pasteboard = MethodChannel('pasteboard');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// What the clipboard holds: copied files, by path, and an image.
  void clipboard({List<String> files = const [], Uint8List? image}) {
    messenger.setMockMethodCallHandler(
      _pasteboard,
      (call) async => switch (call.method) {
        'files' => files,
        'image' => image,
        _ => null,
      },
    );
  }

  tearDown(() => messenger.setMockMethodCallHandler(_pasteboard, null));

  group('the paste shortcut', () {
    Future<void> paste(
      WidgetTester tester,
      TextEditingController field, {
      required bool attaches,
    }) async {
      messenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => switch (call.method) {
          'Clipboard.getData' => {'text': 'some text'},
          'Clipboard.hasStrings' => {'value': true},
          _ => null,
        },
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PasteAttachments(
              onPaste: () async => attaches,
              child: TextField(controller: field, autofocus: true),
            ),
          ),
        ),
      );
      await tester.pump();
      final modifier = defaultTargetPlatform == TargetPlatform.macOS
          ? LogicalKeyboardKey.meta
          : LogicalKeyboardKey.control;
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(modifier);
      await tester.pumpAndSettle();
    }

    final desktops = TargetPlatformVariant.only(TargetPlatform.macOS);

    testWidgets('attaches what the clipboard holds, in place of text', (
      tester,
    ) async {
      final field = TextEditingController();
      await paste(tester, field, attaches: true);
      expect(field.text, isEmpty);
    }, variant: desktops);

    testWidgets('pastes text when there is nothing to attach', (tester) async {
      final field = TextEditingController();
      await paste(tester, field, attaches: false);
      expect(field.text, 'some text');
    }, variant: TargetPlatformVariant.desktop());
  });

  group('the clipboard', () {
    late Directory directory;

    setUp(() => directory = Directory.systemTemp.createTempSync('iolite'));
    tearDown(() => directory.deleteSync(recursive: true));

    test(
      'gives the copied files in order, not the image drawn from them',
      () async {
        final files = [
          for (final (name, bytes) in [
            ('contract.pdf', [1, 2, 3]),
            ('annex.pdf', [4]),
          ])
            File('${directory.path}/$name')..writeAsBytesSync(bytes),
        ];
        clipboard(
          files: [for (final file in files) file.path],
          image: Uint8List(9),
        );

        final pasted = (await clipboardFiles()).files;
        expect(pasted.map((file) => file.name), ['contract.pdf', 'annex.pdf']);
        expect(await (await pasted.first.copy()).read(), [1, 2, 3]);
        expect(await (await pasted.last.copy()).read(), [4]);
        expect(files.every((file) => file.existsSync()), isTrue);
      },
    );

    test('gives a copied image, such as a screenshot', () async {
      clipboard(image: Uint8List.fromList([7, 7]));

      final pasted = (await clipboardFiles()).files.single;
      expect(pasted.name, 'image.png');
      expect(await (await pasted.copy()).read(), [7, 7]);
    });

    test('gives nothing when it holds text only', () async {
      clipboard();
      expect((await clipboardFiles()).files, isEmpty);
    });

    test('refuses a copied file over the limit before reading it', () async {
      final file = File('${directory.path}/film.mkv');
      file.openSync(mode: FileMode.write)
        ..truncateSync(kMaxFileBytes + 1)
        ..closeSync();
      clipboard(files: [file.path]);

      final pasted = (await clipboardFiles()).files.single;
      await expectLater(
        pasted.copy(),
        throwsA(
          isA<ChatFileException>().having(
            (e) => e.problem,
            'problem',
            ChatFileProblem.tooLarge,
          ),
        ),
      );
    });

    test('skips a path that is gone, and a folder', () async {
      clipboard(
        files: ['${directory.path}/gone.png', directory.path],
        image: Uint8List.fromList([5]),
      );
      expect((await clipboardFiles()).files.single.name, 'image.png');
    });
  });
}
