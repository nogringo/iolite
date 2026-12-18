@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/ui/pasted_files.dart';
import 'package:web/web.dart' as web;

/// A paste of [file], or of text alone.
web.ClipboardEvent _paste({web.File? file}) {
  final data = web.DataTransfer();
  if (file == null) {
    data.setData('text/plain', 'some text');
  } else {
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

/// The file of a paste is read by the browser, outside the clock of a test.
Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 100)),
  );
  await tester.pump();
}

void main() {
  testWidgets('a pasted image is taken, and text is left to the field', (
    tester,
  ) async {
    final pasted = <String, Uint8List>{};
    var accepts = true;
    final stop = listenForPastedFiles(
      accepts: () => accepts,
      onFile: (name, bytes) => pasted[name] = bytes,
    );
    addTearDown(stop);
    // a paste event bubbles up from the field the browser pasted into
    final field = web.document.body!;

    final file = web.File(
      [
        Uint8List.fromList([1, 2, 3]).toJS,
      ].toJS,
      'image.png',
      web.FilePropertyBag(type: 'image/png'),
    );
    final image = _paste(file: file);
    field.dispatchEvent(image);
    await settle(tester);
    expect(pasted, {
      'image.png': [1, 2, 3],
    });
    expect(image.defaultPrevented, isTrue);

    final text = _paste();
    field.dispatchEvent(text);
    expect(text.defaultPrevented, isFalse);

    accepts = false;
    pasted.clear();
    final refused = _paste(file: file);
    field.dispatchEvent(refused);
    await settle(tester);
    expect(pasted, isEmpty);
    expect(refused.defaultPrevented, isFalse);

    stop();
    accepts = true;
    field.dispatchEvent(_paste(file: file));
    await settle(tester);
    expect(pasted, isEmpty);
  });
}
