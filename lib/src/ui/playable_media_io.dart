import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:path/path.dart' as p;
import 'package:video_player/video_player.dart';

import 'media_types.dart';

const _prefix = 'iolite_media_';

/// video_player has nothing for the other platforms.
bool get playsVideo => Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

/// An opened file where the players of the platform read it: they take no
/// bytes, or write them to a file they leave behind. [dispose] deletes it.
class PlayableMedia {
  final File _file;
  final String _mimeType;

  PlayableMedia._(this._file, this._mimeType);

  static Future<PlayableMedia> of(Uint8List bytes, String mimeType) async {
    final folder = await Directory.systemTemp.createTemp(_prefix);
    final file = File(p.join(folder.path, 'media.${extensionOf(mimeType)}'));
    await file.writeAsBytes(bytes);
    return PlayableMedia._(file, mimeType);
  }

  Source get audio => DeviceFileSource(_file.path, mimeType: _mimeType);

  VideoPlayerController video() => VideoPlayerController.file(_file);

  Future<void> dispose() => _delete(_file.parent);
}

/// Where a recording goes until [takeRecording].
Future<String> newRecordingPath(String extension) async {
  final folder = await Directory.systemTemp.createTemp(_prefix);
  return p.join(folder.path, 'recording.$extension');
}

/// The recording at [path], which leaves the disk. Null when there is none.
Future<Uint8List?> takeRecording(String path) async {
  final file = File(path);
  try {
    return await file.readAsBytes();
  } on FileSystemException {
    return null;
  } finally {
    await _delete(file.parent);
  }
}

/// Deletes what an app that stopped at once left on the disk.
Future<void> deleteMediaLeftovers() async {
  try {
    await for (final entry in Directory.systemTemp.list(followLinks: false)) {
      if (p.basename(entry.path).startsWith(_prefix)) await _delete(entry);
    }
  } on FileSystemException {
    // nothing is kept there
  }
}

Future<void> _delete(FileSystemEntity entry) async {
  try {
    await entry.delete(recursive: true);
  } on FileSystemException {
    // deleted already, or of someone else
  }
}
