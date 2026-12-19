import 'package:mime/mime.dart';

/// Those `mime` has no extension for, or not the one players know.
const _extensions = {
  'audio/wav': 'wav',
  'audio/x-m4a': 'm4a',
  'audio/flac': 'flac',
  'audio/webm': 'webm',
  'audio/opus': 'opus',
};

/// The extension a file of [mimeType] gets.
String extensionOf(String mimeType) =>
    _extensions[mimeType] ?? extensionFromMime(mimeType) ?? 'bin';

/// [duration] as minutes and seconds.
String formatDuration(Duration duration) {
  final seconds = duration.inSeconds;
  return '${seconds ~/ 60}:${'${seconds % 60}'.padLeft(2, '0')}';
}
