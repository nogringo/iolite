import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:flutter/services.dart';

/// What a notification keeps of a call, as it may outlive iolite.
typedef CallNote = ({String id, String me, String peer, bool isVideo});

/// The calls out of iolite: they ring over the lock screen, and keep the
/// microphone when the user leaves. On Android, iolite does it by its
/// notifications (SystemCalls.kt), and on iOS CallKit does (SystemCalls.swift).
class SystemCalls {
  static const _channel = MethodChannel('iolite/calls');

  static bool get isSupported =>
      !kIsWeb &&
      switch (defaultTargetPlatform) {
        TargetPlatform.android || TargetPlatform.iOS => true,
        _ => false,
      };

  /// Whether the system wants to know of every call from its beginning, before
  /// the eyes of the user or not, and plays all its sounds.
  bool get leads => defaultTargetPlatform == TargetPlatform.iOS;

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

  /// What the user does with a call out of iolite. [onRing] takes the call the
  /// system rings for, with the gift wrap of its offer when it has it, and says
  /// whether it rings here too.
  void listen({
    required Future<void> Function(CallNote note) onAnswer,
    required Future<void> Function(CallNote note) onHangUp,
    required Future<bool> Function(CallNote note, Nip01Event? wrap) onRing,
    required void Function(CallNote note, bool isOn) onMicrophone,
    required void Function(CallNote note, bool isOn) onSpeaker,
  }) => _channel.setMethodCallHandler((call) async {
    final (note, arguments) = switch (call.arguments) {
      final String note => (_decode(note), const {}),
      final Map arguments => (_decode(arguments['note'] as String), arguments),
      _ => throw MissingPluginException(),
    };
    switch (call.method) {
      case 'answer':
        await onAnswer(note);
      case 'hangUp':
        await onHangUp(note);
      case 'ring':
        final wrap = arguments['wrap'] as String?;
        return onRing(
          note,
          wrap == null ? null : Nip01Event.tryFromJson(jsonDecode(wrap)),
        );
      case 'microphone':
        onMicrophone(note, arguments['isOn'] as bool);
      case 'speaker':
        onSpeaker(note, arguments['isOn'] as bool);
    }
    return null;
  });

  /// iolite can take a call: what [listen] was told of too early comes now.
  Future<void> open() async {
    if (leads) await _invoke('listen');
  }

  /// Whether a call may ring while the device is locked. On iOS, iolite has to
  /// reach its keys then.
  Future<bool> mayRing() async =>
      !leads || (await _channel.invokeMethod<bool>('mayRing') ?? false);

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

  /// It rings no more, answered or not. On Android, iolite stays over the lock
  /// screen.
  Future<void> settle(CallNote note) =>
      _invoke('settle', {'note': _encode(note)});

  /// The call that rings, maybe since before iolite was last stopped.
  Future<CallNote?> ringing() async {
    final note = await _channel.invokeMethod<String>('ringing');
    return note == null ? null : _decode(note);
  }

  /// Keeps the microphone, and the camera with [hasCamera]. [atEar], the
  /// screen goes dark next to the cheek. The rest is for a system that
  /// [leads]: with [ringsBack], the user hears that it rings for the other.
  Future<void> hold(
    CallNote note, {
    required String name,
    required String text,
    required String channelName,
    required bool hasCamera,
    required bool atEar,
    required bool microphoneOn,
    required bool speakerOn,
    required bool ringsBack,
    DateTime? connectedAt,
  }) => _invoke('hold', {
    'note': _encode(note),
    'name': name,
    'text': text,
    'channelName': channelName,
    'hasCamera': hasCamera,
    'atEar': atEar,
    'microphoneOn': microphoneOn,
    'speakerOn': speakerOn,
    'ringsBack': ringsBack,
    'connectedAt': connectedAt?.millisecondsSinceEpoch,
  });

  /// The call is over.
  Future<void> clear(CallNote note) =>
      _invoke('clear', {'note': _encode(note)});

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
