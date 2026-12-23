import 'package:flutter/widgets.dart';

import 'call_relays.dart';
import 'call_signals.dart';

enum CallLinkState {
  connected,

  /// It may come back by itself.
  interrupted,

  /// It will not come back.
  lost,
}

/// The user or the system keeps the microphone from the call.
class NoMicrophoneException implements Exception {
  const NoMicrophoneException();
}

/// The user or the system keeps the camera from the call.
class NoCameraException implements Exception {
  const NoCameraException();
}

/// A call would tell the address that the VPN of the user hides.
class ExposedByCallException implements Exception {
  const ExposedByCallException();
}

/// The address of the device is to stay hidden, and no server was found to carry
/// the call.
class NoCallRelayException implements Exception {
  const NoCallRelayException();
}

/// The sound and the picture between this device and another, with the
/// microphone and the camera it takes. Its session descriptions hold the
/// candidates found in time, and [OpenCallLink] tells the later ones.
abstract interface class CallLink {
  /// Whether it only goes through the VPN of the user, which may not carry it.
  bool get isOnVpn;

  bool get hasCamera;

  /// What the camera of this device films, null when it is off.
  Widget? get localView;

  /// What the other sends, black when they send no picture.
  Widget? get remoteView;

  /// The session description that proposes what this device sends now.
  Future<String> offer();

  /// The answer to [offer].
  Future<String> answer(String offer);

  /// Takes the answer to what [offer] gave.
  Future<void> accept(String answer);

  /// Takes back what [offer] gave.
  Future<void> rollBack();

  /// Not before [answer] or [accept].
  Future<void> addCandidate(CallCandidate candidate);

  void setMicrophone(bool isOn);

  /// Throws a [NoCameraException]. The other learns of it by a new [offer].
  Future<void> setCamera(bool isOn);
  Future<void> switchCamera();

  /// Between the loudspeaker and the earpiece of a phone.
  Future<void> setSpeaker(bool isOn);

  Future<void> close();
}

/// Takes the microphone, and the camera [withCamera] when it can. Throws a
/// [NoMicrophoneException], an [ExposedByCallException] or a
/// [NoCallRelayException].
typedef OpenCallLink = Future<CallLink> Function({
  required bool withCamera,

  /// Whether to propose to receive a picture.
  required bool wantsVideo,

  /// Those that may carry the call. It never fails.
  required Future<List<CallRelay>> relays,

  /// Whether the call only goes through them, for the other not to learn the
  /// address of this device.
  required bool hidesAddress,
  required void Function(CallLinkState state) onState,
  required void Function(CallCandidate candidate) onCandidate,
});
