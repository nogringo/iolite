import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/shares.dart';
import 'package:iolite/src/storage/local_file.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('iolite/shares');
  late Shares shares;

  /// What the system holds for iolite.
  Map<String, Object?>? held;
  late List<Object?> discarded;
  late Map<Object?, Object?> copied;
  late Future<void> Function(String path) copy;

  setUp(() {
    shares = Shares();
    held = null;
    discarded = [];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'take':
          final taken = held;
          held = null;
          return taken;
        case 'discard':
          discarded.add(call.arguments);
        case 'copy':
          copied = call.arguments as Map;
          await copy(copied['path']! as String);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  });

  Map<String, Object?> android(String uri) => {
    'text': '',
    'files': [
      {'uri': uri, 'name': 'photo.jpg'},
    ],
  };

  test('a file of another Android app is copied where iolite says', () async {
    held = android('content://photos/1');
    await shares.look();
    copy = (path) => File(path).writeAsBytes([1, 2, 3]);
    final file = shares.take()!.files.single;
    expect(file.name, 'photo.jpg');
    final local = await file.copy();
    expect(await local.read(), [1, 2, 3]);
    expect(local.isTemporary, isTrue);
    expect(copied['uri'], 'content://photos/1');
    expect(copied['maxBytes'], kMaxFileBytes);
    await local.discard();

    expect(shares.value, isNull);
    await shares.look();
    expect(shares.value, isNull);
  });

  test('a file that Android refuses or that is too large leaves nothing on '
      'the disk', () async {
    for (final (code, problem) in [
      ('unread', isA<PlatformException>()),
      (
        'over limit',
        isA<ChatFileException>().having(
          (e) => e.problem,
          'problem',
          ChatFileProblem.tooLarge,
        ),
      ),
    ]) {
      held = android('file:///data/data/com.nogringo.iolite/files/iolite.db');
      await shares.look();
      copy = (path) async {
        File(path).writeAsBytesSync([1]);
        throw PlatformException(code: code);
      };
      await expectLater(shares.take()!.files.single.copy(), throwsA(problem));
      expect(File(copied['path']! as String).parent.existsSync(), isFalse);
    }
  });

  test('the files of the share extension of iOS are taken as they are, and '
      'their folder goes', () async {
    final folder = Directory.systemTemp.createTempSync('share');
    addTearDown(() => folder.deleteSync(recursive: true));
    final photo = File('${folder.path}/0')..writeAsBytesSync([1, 2, 3]);
    held = {
      'text': 'Look',
      'files': [
        {'path': photo.path, 'name': 'photo.jpg'},
        {'name': 'lost.jpg'},
      ],
      'folder': folder.path,
    };
    await shares.look();
    final given = shares.take()!;
    expect(given.text, 'Look');
    final local = await given.files.first.copy();
    expect(await local.read(), [1, 2, 3]);
    expect(photo.existsSync(), isFalse);
    await local.discard();
    await expectLater(
      () => given.files.last.copy(),
      throwsA(isA<PlatformException>()),
    );
    expect(discarded, isEmpty);
    await given.discard();
    expect(discarded, [folder.path]);
  });

  test('the last share takes the place of the one that waited, but for one '
      'with nothing in it', () async {
    Map<String, Object?> ios(String text) => {
      'text': text,
      'files': <Object?>[],
      'folder': text,
    };
    for (final text in ['one', 'two']) {
      held = ios(text);
      await shares.look();
    }
    expect(discarded, ['one']);
    held = {...ios(''), 'folder': 'empty'};
    await shares.look();
    expect(discarded, ['one', 'empty']);
    expect(shares.value!.text, 'two');
  });
}
