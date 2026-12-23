import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What a notification keeps of a call, as it may outlive iolite.
typedef CallNote = ({String id, String me, String peer, bool isVideo});

/// The calls out of iolite, on Android: they ring over the lock screen, and
/// keep the microphone when the user leaves (SystemCalls.kt).
class SystemCalls {
  static const _channel = MethodChannel('iolite/calls');

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static String _encode(CallNote note) =>
      jsonEncode([note.id, note.me, note.peer, note.isVideo]);

  static CallNote _decode(String note) {
    final [id, me, peer, isVideo] = jsonDecode(note) as List;
    return (
      id: id as String,
      me: me as String,
      peer: peer as String,
      isVideo: isVideo as bool,
    );
  }

  /// What the user does with a call in its notification.
  void listen({
    required Future<void> Function(CallNote note) onAnswer,
    required Future<void> Function(CallNote note) onHangUp,
  }) => _channel.setMethodCallHandler((call) async {
    final note = _decode(call.arguments as String);
    switch (call.method) {
      case 'answer':
        await onAnswer(note);
      case 'hangUp':
        await onHangUp(note);
    }
  });

  /// Rings until [settle], [clear], or [lasts] is over.
  Future<void> ring(
    CallNote note, {
    required String name,
    required String text,
    required String channelName,
    required Duration lasts,
    String? identity,
  }) => _invoke('ring', {
    'note': _encode(note),
    'name': name,
    'text': text,
    'channelName': channelName,
    'lasts': lasts.inMilliseconds,
    'isVideo': note.isVideo,
    'identity': identity,
  });

  /// The user answered: it rings no more, and iolite stays over the lock
  /// screen.
  Future<void> settle() => _invoke('settle');

  /// The call that rings, maybe since before iolite was last stopped.
  Future<CallNote?> ringing() async {
    final note = await _channel.invokeMethod<String>('ringing');
    return note == null ? null : _decode(note);
  }

  /// Keeps the microphone, and the camera with [hasCamera]. [atEar], the
  /// screen goes dark next to the cheek.
  Future<void> hold(
    CallNote note, {
    required String name,
    required String text,
    required String channelName,
    required bool hasCamera,
    required bool atEar,
    DateTime? connectedAt,
  }) => _invoke('hold', {
    'note': _encode(note),
    'name': name,
    'text': text,
    'channelName': channelName,
    'hasCamera': hasCamera,
    'atEar': atEar,
    'connectedAt': connectedAt?.millisecondsSinceEpoch,
  });

  Future<void> clear() => _invoke('clear');

  /// Asks the user to unlock the device before they leave the call for their
  /// messages. True when it is unlocked.
  Future<bool> unlock() async =>
      await _channel.invokeMethod<bool>('unlock') ?? false;

  static Future<void> _invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on PlatformException catch (e) {
      debugPrint('The system did not take a call: $e');
    }
  }
}
