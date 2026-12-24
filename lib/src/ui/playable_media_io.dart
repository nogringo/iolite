import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:path/path.dart' as p;
import 'package:video_player/video_player.dart';

import '../storage/local_file.dart';
import 'media_types.dart';

/// video_player has nothing for the other platforms.
bool get playsVideo => Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

/// An opened file where the players of the platform read it: some of them go by
/// its extension, and it is kept without one. [dispose] leaves only that one.
class PlayableMedia {
  final File _file;
  final String _mimeType;

  PlayableMedia._(this._file, this._mimeType);

  static Future<PlayableMedia> of(LocalFile opened, String mimeType) async {
    final folder = await newTemporaryFolder();
    final path = p.join(folder.path, 'media.${extensionOf(mimeType)}');
    try {
      await Link(path).create(opened.path);
    } on FileSystemException {
      // Windows keeps links for administrators
      await File(opened.path).copy(path);
    }
    return PlayableMedia._(File(path), mimeType);
  }

  Source get audio => DeviceFileSource(_file.path, mimeType: _mimeType);

  VideoPlayerController video() => VideoPlayerController.file(_file);

  Future<void> dispose() => deleteEntry(_file.parent);
}

/// Where a recording goes until [takeRecording].
Future<String> newRecordingPath(String extension) async {
  final folder = await newTemporaryFolder();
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
    await deleteEntry(file.parent);
  }
}

/// Deletes what an app that stopped at once left on the disk.
Future<void> deleteMediaLeftovers() => deleteTemporaryFiles();
