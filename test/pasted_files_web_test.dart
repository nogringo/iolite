@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/ui/pasted_files.dart';
import 'package:web/web.dart' as web;

/// A paste of [files], or of text alone.
web.ClipboardEvent _paste({List<web.File> files = const []}) {
  final data = web.DataTransfer();
  if (files.isEmpty) data.setData('text/plain', 'some text');
  for (final file in files) {
    data.items.add(file);
  }
  return web.ClipboardEvent(
    'paste',
    web.ClipboardEventInit(
      clipboardData: data,
      bubbles: true,
      cancelable: true,
      composed: true,
    ),
  );
}

/// The files of a paste are read by the browser, one after the other, outside
/// the clock of a test.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
}

void main() {
  testWidgets('pasted files are taken, and text is left to the field', (
    tester,
  ) async {
    final pasted = <String, Uint8List>{};
    var accepts = true;
    final stop = listenForPastedFiles(
      accepts: () => accepts,
      onFiles: (given) async {
        for (final file in given.files) {
          pasted[file.name] = await (await file.copy()).read();
        }
      },
    );
    addTearDown(stop);
    // a paste event bubbles up from the field the browser pasted into
    final field = web.document.body!;

    final files = [
      for (final (name, bytes) in [
        ('image.png', [1, 2, 3]),
        ('other.png', [4]),
      ])
        web.File(
          [Uint8List.fromList(bytes).toJS].toJS,
          name,
          web.FilePropertyBag(type: 'image/png'),
        ),
    ];
    final images = _paste(files: files);
    field.dispatchEvent(images);
    await settle(tester);
    expect(pasted, {
      'image.png': [1, 2, 3],
      'other.png': [4],
    });
    expect(images.defaultPrevented, isTrue);

    final text = _paste();
    field.dispatchEvent(text);
    expect(text.defaultPrevented, isFalse);

    accepts = false;
    pasted.clear();
    final refused = _paste(files: files);
    field.dispatchEvent(refused);
    await settle(tester);
    expect(pasted, isEmpty);
    expect(refused.defaultPrevented, isFalse);

    stop();
    accepts = true;
    field.dispatchEvent(_paste(files: files));
    await settle(tester);
    expect(pasted, isEmpty);
  });
}
