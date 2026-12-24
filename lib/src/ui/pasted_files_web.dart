import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../storage/local_file.dart';

/// Calls [onFile] with the image or the file pasted into the page, while it
/// [accepts] one. Flutter leaves the paste shortcut to the browser, which
/// pastes only text into a field. Returns what stops listening.
void Function() listenForPastedFiles({
  required bool Function() accepts,
  required void Function(String name, Uint8List bytes) onFile,
}) {
  void onPaste(web.ClipboardEvent event) {
    final files = event.clipboardData?.files;
    final file = files == null || files.length == 0 ? null : files.item(0);
    if (file == null || !accepts()) return;
    event.preventDefault();
    file.arrayBuffer().toDart.then(
      (buffer) => onFile(file.name, buffer.toDart.asUint8List()),
    );
  }

  final listener = onPaste.toJS;
  web.document.addEventListener('paste', listener);
  return () => web.document.removeEventListener('paste', listener);
}

/// The page is told what is pasted, see [listenForPastedFiles].
Future<({String name, LocalFile file})?> clipboardFile() async => null;

bool get canCopyImages => true;

/// Puts a PNG in the clipboard, the one image format browsers write. Throws
/// when the browser refuses.
Future<void> copyImage(Uint8List png) async {
  final blob = web.Blob(
    [png.toJS].toJS,
    web.BlobPropertyBag(type: 'image/png'),
  );
  final item = web.ClipboardItem({'image/png': blob}.jsify()! as JSObject);
  await web.window.navigator.clipboard.write([item].toJS).toDart;
}
