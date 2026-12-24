import 'dart:io';

import 'package:flutter/services.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:path/path.dart' as p;

import '../chat/chat_service.dart';
import '../storage/local_file.dart';

/// A browser tells its page what is pasted. Elsewhere the paste shortcut
/// asks [clipboardFile].
void Function() listenForPastedFiles({
  required bool Function() accepts,
  required void Function(String name, Uint8List bytes) onFile,
}) => () {};

/// The file or the image in the clipboard, null when it holds neither.
/// Throws a [ChatFileException] for a file over [kMaxFileBytes], before it is
/// copied.
Future<({String name, LocalFile file})?> clipboardFile() async {
  // pasteboard needs a FileProvider in the manifest there
  if (Platform.isAndroid) return null;
  // first: the image of a copied file is its icon, or the file drawn again
  for (final path in await _clipboard(Pasteboard.files) ?? const <String>[]) {
    try {
      if (!await FileSystemEntity.isFile(path)) continue;
      final file = await LocalFile.at(path);
      if (file.length > kMaxFileBytes) {
        throw const ChatFileException(ChatFileProblem.tooLarge);
      }
      return (name: p.basename(path), file: await file.copy());
    } on LocalFileException {
      continue;
    }
  }
  final image = await _clipboard(() => Pasteboard.image);
  return image == null
      ? null
      : (name: 'image.png', file: await LocalFile.of(image));
}

/// Null on a platform where the plugin does not read this.
Future<T?> _clipboard<T>(Future<T?> Function() read) async {
  try {
    return await read();
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

/// Where the plugin writes an image to the clipboard. On Android it needs a
/// FileProvider in the manifest.
bool get canCopyImages =>
    Platform.isMacOS || Platform.isIOS || Platform.isWindows;

/// Puts a PNG in the clipboard.
Future<void> copyImage(Uint8List png) => Pasteboard.writeImage(png);
