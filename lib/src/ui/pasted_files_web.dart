import 'dart:js_interop';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:web/web.dart' as web;

import '../chat/chat_service.dart';
import '../storage/local_file.dart';
import 'given_file.dart';

/// Calls [onFiles] with the files or the image pasted into the page, while it
/// [accepts] them. Flutter leaves the paste shortcut to the browser, which
/// pastes only text into a field. Returns what stops listening.
void Function() listenForPastedFiles({
  required bool Function() accepts,
  required void Function(GivenFiles files) onFiles,
}) {
  void onPaste(web.ClipboardEvent event) {
    final pasted = event.clipboardData?.files;
    if (pasted == null || pasted.length == 0 || !accepts()) return;
    event.preventDefault();
    // now: the browser empties the list after the event
    final files = [for (var i = 0; i < pasted.length; i++) pasted.item(i)!];
    onFiles(
      GivenFiles([
        for (final file in files)
          GivenFile(
            file.name,
            () => _copy(
              file.size,
              () async =>
                  (await file.arrayBuffer().toDart).toDart.asUint8List(),
            ),
          ),
      ]),
    );
  }

  final listener = onPaste.toJS;
  web.document.addEventListener('paste', listener);
  return () => web.document.removeEventListener('paste', listener);
}

Future<LocalFile> _copy(int length, Future<Uint8List> Function() read) async {
  if (length > kMaxFileBytes) {
    throw const ChatFileException(ChatFileProblem.tooLarge);
  }
  final Uint8List bytes;
  try {
    bytes = await read();
  } catch (_) {
    // what a browser throws is no Exception
    throw const FormatException('The browser did not read the file');
  }
  return LocalFile.of(bytes);
}

/// The page is told what is pasted, see [listenForPastedFiles].
Future<GivenFiles> clipboardFiles() async => const GivenFiles([]);

/// The files the user dropped. A folder is refused once copied.
Future<GivenFiles> droppedFiles(List<DropItem> items) async => GivenFiles([
  for (final item in items)
    GivenFile(
      item.name,
      item is DropItemDirectory
          ? () => throw const ChatFileException(ChatFileProblem.folder)
          : () async => _copy(await item.length(), item.readAsBytes),
    ),
], discard: () async => _forget(items));

/// The browser keeps what an address stands for as long as the page is open.
void _forget(List<DropItem> items) {
  for (final item in items) {
    web.URL.revokeObjectURL(item.path);
    if (item is DropItemDirectory) _forget(item.children);
  }
}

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
