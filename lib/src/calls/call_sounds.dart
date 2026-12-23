import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

enum CallSound {
  /// Someone calls the user.
  ring('sounds/ring.wav'),

  /// The other was told that the user calls.
  ringback('sounds/ringback.wav');

  final String asset;
  const CallSound(this.asset);

  AudioContext get _context => switch (this) {
    ring => AudioContext(
      android: const AudioContextAndroid(
        contentType: AndroidContentType.sonification,
        usageType: AndroidUsageType.notificationRingtone,
        audioFocus: AndroidAudioFocus.gainTransient,
      ),
      // which follows the silent switch
      iOS: AudioContextIOS(category: AVAudioSessionCategory.soloAmbient),
    ),
    // next to the microphone, which the call has
    ringback => AudioContext(
      android: const AudioContextAndroid(
        contentType: AndroidContentType.sonification,
        usageType: AndroidUsageType.voiceCommunicationSignalling,
        audioFocus: AndroidAudioFocus.none,
      ),
      iOS: AudioContextIOS(
        category: AVAudioSessionCategory.playAndRecord,
        options: const {AVAudioSessionOptions.allowBluetooth},
      ),
    ),
  };
}

/// What the user hears before the two can speak.
class CallSounds {
  CallSound? _wanted;
  Future<void> _changes = Future.value();

  /// Plays [sound] again and again, or nothing. Completes once the one before
  /// is over.
  Future<void> play(CallSound? sound) {
    if (sound == _wanted) return _changes;
    _wanted = sound;
    return _changes = _changes.then((_) => _change(sound));
  }

  AudioPlayer? _player;

  Future<void> _change(CallSound? sound) async {
    try {
      final before = _player;
      _player = null;
      await before?.dispose();
      if (sound == null || sound != _wanted) return;
      final player = _player = AudioPlayer();
      if (!kIsWeb) await player.setAudioContext(sound._context);
      await player.setReleaseMode(ReleaseMode.loop);
      await player.play(AssetSource(sound.asset));
    } catch (e) {
      // a browser plays nothing in a page the user did not touch
      debugPrint('The sound of a call did not play: $e');
    }
  }
}
