import 'dart:js_interop';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:video_player/video_player.dart';
import 'package:web/web.dart' as web;

bool get playsVideo => true;

/// An opened file where the players of the browser read it. [dispose] frees
/// it.
class PlayableMedia {
  final String _url;
  final String _mimeType;

  PlayableMedia._(this._url, this._mimeType);

  static Future<PlayableMedia> of(Uint8List bytes, String mimeType) async {
    final blob = web.Blob(
      [bytes.toJS].toJS,
      web.BlobPropertyBag(type: mimeType),
    );
    return PlayableMedia._(web.URL.createObjectURL(blob), mimeType);
  }

  Source get audio => UrlSource(_url, mimeType: _mimeType);

  VideoPlayerController video() =>
      VideoPlayerController.networkUrl(Uri.parse(_url));

  Future<void> dispose() async => web.URL.revokeObjectURL(_url);
}

/// The browser keeps a recording in memory.
Future<String> newRecordingPath(String extension) async => '';

/// The recording at the blob url [path], which is freed. Null when there is
/// none.
Future<Uint8List?> takeRecording(String path) async {
  if (path.isEmpty) return null;
  try {
    final answer = await web.window.fetch(path.toJS).toDart;
    return (await answer.arrayBuffer().toDart).toDart.asUint8List();
  } catch (_) {
    return null;
  } finally {
    web.URL.revokeObjectURL(path);
  }
}

Future<void> deleteMediaLeftovers() async {}
