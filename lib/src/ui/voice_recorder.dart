import 'dart:typed_data';

import 'package:record/record.dart';

import 'playable_media.dart';

/// Records the microphone in a format every device plays.
class VoiceRecorder {
  final _recorder = AudioRecorder();
  String? _path;
  late String _mimeType;

  /// Not every browser writes AAC.
  static const _formats = [
    (
      config: RecordConfig(
        encoder: AudioEncoder.aacLc,
        bitRate: 48000,
        numChannels: 1,
      ),
      mimeType: 'audio/mp4',
      extension: 'm4a',
    ),
    (
      config: RecordConfig(
        encoder: AudioEncoder.wav,
        sampleRate: 16000,
        numChannels: 1,
      ),
      mimeType: 'audio/wav',
      extension: 'wav',
    ),
  ];

  /// False when the user, or the device, keeps the microphone closed.
  Future<bool> start() async {
    if (!await _recorder.hasPermission()) return false;
    for (final format in _formats) {
      if (!await _recorder.isEncoderSupported(format.config.encoder)) continue;
      final path = _path = await newRecordingPath(format.extension);
      _mimeType = format.mimeType;
      await _recorder.start(format.config, path: path);
      return true;
    }
    throw UnsupportedError('This device writes no format iolite sends');
  }

  /// What was recorded, null when nothing was.
  Future<({Uint8List bytes, String mimeType})?> stop() async {
    final started = _path;
    if (started == null) return null;
    _path = null;
    final bytes = await takeRecording(await _recorder.stop() ?? started);
    return bytes == null || bytes.isEmpty
        ? null
        : (bytes: bytes, mimeType: _mimeType);
  }

  /// Stops without keeping anything.
  Future<void> cancel() async {
    final started = _path;
    if (started == null) return;
    _path = null;
    await _recorder.cancel();
    await takeRecording(started);
  }

  Future<void> dispose() async {
    await cancel();
    await _recorder.dispose();
  }
}
