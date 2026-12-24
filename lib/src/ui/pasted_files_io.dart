import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/services.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:path/path.dart' as p;

import '../chat/chat_service.dart';
import '../storage/local_file.dart';
import 'given_file.dart';

/// A browser tells its page what is pasted. Elsewhere the paste shortcut
/// asks [clipboardFiles].
void Function() listenForPastedFiles({
  required bool Function() accepts,
  required void Function(GivenFiles files) onFiles,
}) => () {};

/// The files or the image in the clipboard, empty when it holds neither.
Future<GivenFiles> clipboardFiles() async {
  // pasteboard needs a FileProvider in the manifest there
  if (Platform.isAndroid) return const GivenFiles([]);
  // first: the image of a copied file is its icon, or the file drawn again
  final files = [
    for (final path in await _clipboard(Pasteboard.files) ?? const <String>[])
      if (await FileSystemEntity.isFile(path)) _fileAt(path),
  ];
  if (files.isNotEmpty) return GivenFiles(files);
  final image = await _clipboard(() => Pasteboard.image);
  return GivenFiles([
    if (image != null) GivenFile('image.png', () => LocalFile.of(image)),
  ]);
}

/// The files among what the user dropped. A folder is refused once copied, and
/// what is neither, such as a text, is left out.
Future<GivenFiles> droppedFiles(List<DropItem> items) async => GivenFiles(
  [
    for (final DropItem(:path) in items)
      ...switch (await FileSystemEntity.type(path)) {
        FileSystemEntityType.file => [_fileAt(path)],
        FileSystemEntityType.directory => [
          GivenFile(
            p.basename(path),
            () => throw const ChatFileException(ChatFileProblem.folder),
          ),
        ],
        _ => const <GivenFile>[],
      },
  ],
  // on macOS, Photos or a browser writes them to a folder made for the drop
  discard: () => Future.wait([
    for (final folder in {
      for (final item in items)
        if (item.fromPromise) p.dirname(item.path),
    })
      deleteEntry(Directory(folder)),
  ]),
);

GivenFile _fileAt(String path) => GivenFile(p.basename(path), () async {
  final file = await LocalFile.at(path);
  if (file.length > kMaxFileBytes) {
    throw const ChatFileException(ChatFileProblem.tooLarge);
  }
  return file.copy();
});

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
