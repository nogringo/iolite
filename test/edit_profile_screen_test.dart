import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dostr_core/dostr_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/profile_editor.dart';
import 'package:iolite/src/ui/avatar_picture.dart';
import 'package:iolite/src/ui/edit_profile_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

const _red = Color(0xFFFF0000);
const _blue = Color(0xFF0000FF);

/// A PNG whose left half is red and whose right half is blue.
Future<Uint8List> _twoHalves(int width, int height) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder)
    ..drawRect(
      Rect.fromLTWH(0, 0, width / 2, height.toDouble()),
      Paint()..color = _red,
    )
    ..drawRect(
      Rect.fromLTWH(width / 2, 0, width / 2, height.toDouble()),
      Paint()..color = _blue,
    );
  final image = await recorder.endRecording().toImage(width, height);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  return png!.buffer.asUint8List();
}

Future<ui.Image> _decoded(Uint8List bytes) async =>
    (await (await ui.instantiateImageCodec(bytes)).getNextFrame()).image;

Future<Color> _pixel(ui.Image image, int x, int y) async {
  final data = (await image.toByteData())!;
  final at = (y * image.width + x) * 4;
  return Color.fromARGB(
    data.getUint8(at + 3),
    data.getUint8(at),
    data.getUint8(at + 1),
    data.getUint8(at + 2),
  );
}

class _Editor implements ProfileEditor {
  @override
  final String me = 'ab' * 32;
  Nip01Event? current;
  String? notRead;
  String? notSaved;
  final saved =
      <
        ({Nip01Event? current, String name, Uint8List? picture, bool removed})
      >[];

  @override
  Future<Nip01Event?> read() async {
    if (notRead case final reason?) throw ProfileNotReadException(reason);
    return current;
  }

  @override
  Future<void> save({
    required Nip01Event? current,
    required String name,
    Uint8List? picture,
    bool removePicture = false,
  }) async {
    if (notSaved case final reason?) throw Exception(reason);
    saved.add((
      current: current,
      name: name,
      picture: picture,
      removed: removePicture,
    ));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('a picture is cut to a square from its middle, no larger than '
      'a profile picture', (tester) async {
    await tester.runAsync(() async {
      final wide = await _decoded(
        (await avatarPictureOf(await _twoHalves(1000, 500)))!,
      );
      expect((wide.width, wide.height), (kAvatarSide, kAvatarSide));
      expect(await _pixel(wide, 20, 200), _red);
      expect(await _pixel(wide, 380, 200), _blue);

      final small = await _decoded(
        (await avatarPictureOf(await _twoHalves(60, 100)))!,
      );
      expect((small.width, small.height), (60, 60));

      expect(await avatarPictureOf(Uint8List.fromList([1, 2, 3])), isNull);
    });
  });

  group('the screen', () {
    late _Editor editor;
    Uint8List? picked;

    Future<void> open(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(body: Text('home')),
        ),
      );
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(
            MaterialPageRoute<void>(
              builder: (_) => EditProfileScreen(
                editor: editor,
                pickImage: () async => picked,
              ),
            ),
          );
      await tester.pumpAndSettle();
    }

    bool canSave(WidgetTester tester) =>
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
            .onPressed !=
        null;

    setUp(() {
      picked = null;
      editor = _Editor()
        ..current = Nip01Event(
          pubkey: 'ab' * 32,
          kind: 0,
          content: jsonEncode({'name': 'Alice', 'about': 'hello'}),
        );
    });

    testWidgets('saves a name that changed, then closes', (tester) async {
      await open(tester);
      expect(find.widgetWithText(TextField, 'Alice'), findsOneWidget);
      expect(canSave(tester), isFalse);

      await tester.enterText(find.byType(TextField), ' Alice B. ');
      await tester.pump();
      expect(canSave(tester), isTrue);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(editor.saved.single.name, 'Alice B.');
      expect(editor.saved.single.current, editor.current);
      expect(editor.saved.single.picture, isNull);
      expect(editor.saved.single.removed, isFalse);
      expect(find.text('home'), findsOneWidget);
      expect(find.text('Edit profile'), findsNothing);
    });

    testWidgets('a profile that was not read cannot be saved', (tester) async {
      editor.notRead = 'wss://relay.test: timeout';
      await open(tester);
      expect(find.textContaining('wss://relay.test: timeout'), findsOneWidget);
      expect(find.text('Save'), findsNothing);

      editor.notRead = null;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'Alice'), findsOneWidget);
    });

    testWidgets('a picked picture is saved as a square', (tester) async {
      picked = (await tester.runAsync(() => _twoHalves(300, 200)))!;
      await open(tester);
      expect(find.text('Remove the picture'), findsNothing);

      await tester.tap(find.text('Choose a picture'));
      for (
        var i = 0;
        i < 100 && find.text('Remove the picture').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(find.text('Remove the picture'), findsOneWidget);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final sent = editor.saved.single.picture!;
      final image = (await tester.runAsync(() => _decoded(sent)))!;
      expect((image.width, image.height), (200, 200));
    });

    testWidgets('the picture of the profile is removed', (tester) async {
      editor.current = Nip01Event(
        pubkey: 'ab' * 32,
        kind: 0,
        content: jsonEncode({
          'name': 'Alice',
          'picture': 'https://example.com/alice.png',
        }),
      );
      await open(tester);
      expect(canSave(tester), isFalse);

      await tester.tap(find.text('Remove the picture'));
      await tester.pump();
      expect(find.text('Remove the picture'), findsNothing);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(editor.saved.single.removed, isTrue);
      expect(editor.saved.single.picture, isNull);
      expect(editor.saved.single.name, 'Alice');
    });

    testWidgets('stays open and says why when the profile is not saved', (
      tester,
    ) async {
      editor.notSaved = 'the signer refused';
      await open(tester);
      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.textContaining('the signer refused'), findsOneWidget);
      expect(find.text('Edit profile'), findsOneWidget);
      expect(canSave(tester), isTrue);
    });

    testWidgets('a file that is not an image is refused', (tester) async {
      picked = Uint8List.fromList([1, 2, 3]);
      await open(tester);
      await tester.tap(find.text('Choose a picture'));
      for (
        var i = 0;
        i < 100 && find.textContaining('not an image').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(find.textContaining('not an image'), findsOneWidget);
      expect(canSave(tester), isFalse);
    });
  });
}
