import 'dart:async';
import 'dart:io';

import 'package:android_file_picker/android_file_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:iolite/src/storage/asked_files.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';
import 'package:iolite/src/ui/file_widgets.dart';
import 'package:iolite/src/ui/given_file.dart';
import 'package:iolite/src/ui/lost_files.dart';

import 'fake_camera.dart';
import 'fake_picker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakePicker picker;
  late Directory folder;

  setUp(() {
    final cameraBefore = ImagePickerPlatform.instance;
    final pickerBefore = FilePickerPlatform.instance;
    ImagePickerPlatform.instance = FakeCamera();
    FilePickerPlatform.instance = picker = FakePicker();
    folder = Directory.systemTemp.createTempSync('lost');
    addTearDown(() {
      ImagePickerPlatform.instance = cameraBefore;
      FilePickerPlatform.instance = pickerBefore;
      folder.deleteSync(recursive: true);
    });
  });

  LostFilePickerResult lost(String name) => LostFilePickerResult(
    files: FakePicker.files([
      (File('${folder.path}/$name')..writeAsBytesSync([1])).path,
    ]),
  );

  testWidgets('files are looked for once iolite is in front, however long the '
      'picker stays over it', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    GivenFiles? given;
    unawaited(lostFiles().then((files) => given = files));
    await tester.pump(const Duration(minutes: 1));
    expect(given, isNull);

    picker.lost = lost('me.jpg');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(given!.files.single.name, 'me.jpg');
  });

  test('a picture for the profile does not go to the conversation behind it, '
      'which was left without an answer', () async {
    picker.open = Completer();
    final asked = AskedFiles(SqliteLocalStore.inMemory());

    /// The screen of the system opens, and never answers.
    Future<FilesRequest> ask(
      Future<GivenFiles> Function() source,
      FilesPurpose purpose,
    ) async {
      final request = FilesRequest(asked);
      picker.asked = null;
      unawaited(request.ask(source, purpose: purpose));
      while (picker.asked == null) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return request;
    }

    final conversation = await ask(pickFiles, const ForConversation({'bob'}));
    final profile = await ask(pickImage, const ForProfile('Alice'));
    expect(await asked.read(), isA<ForProfile>());

    picker.lost = lost('me.jpg');
    expect((await conversation.lost()).files, isEmpty);
    expect((await profile.lost()).files.single.name, 'me.jpg');
    expect(await asked.read(), isNull);
  });
}
