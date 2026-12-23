import 'package:flutter/widgets.dart';
import 'package:iolite/src/calls/call_link.dart';
import 'package:iolite/src/calls/call_relays.dart';
import 'package:iolite/src/calls/call_signals.dart';

/// Stands for WebRTC: it connects as soon as both sides have a description,
/// and writes what was asked of it.
class FakeCallLink implements CallLink {
  final void Function(CallLinkState state) onState;
  final void Function(CallCandidate candidate) onCandidate;
  final bool wantsVideo;
  final bool cameraWorks;

  /// Whether it connects by itself.
  final bool connects;

  @override
  final bool isOnVpn;

  @override
  bool hasCamera;
  bool? microphone;
  bool? speaker;
  bool isClosed = false;
  int rolledBack = 0;
  int described = 0;
  final candidates = <String>[];
  final remote = <String>[];

  FakeCallLink({
    required this.onState,
    required this.onCandidate,
    required this.wantsVideo,
    required this.hasCamera,
    this.cameraWorks = true,
    this.connects = true,
    this.isOnVpn = false,
  });

  String get _description {
    described++;
    // as WebRTC counts them: two answers of one second are not one event
    final audio =
        'v=0\r\no=- 1 $described IN IP4 127.0.0.1\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=sendrecv\r\n';
    if (hasCamera) return '${audio}m=video 9 X 96\r\na=sendrecv\r\n';
    if (wantsVideo) return '${audio}m=video 9 X 96\r\na=recvonly\r\n';
    return audio;
  }

  void _take(String description) {
    remote.add(description);
    if (connects) onState(CallLinkState.connected);
  }

  @override
  Widget? get localView => hasCamera ? const SizedBox.expand() : null;

  @override
  Widget? get remoteView => const SizedBox.expand();

  @override
  Future<String> offer() async => _description;

  @override
  Future<String> answer(String offer) async {
    _take(offer);
    return _description;
  }

  @override
  Future<void> accept(String answer) async => _take(answer);

  @override
  Future<void> rollBack() async => rolledBack++;

  @override
  Future<void> addCandidate(CallCandidate candidate) async {
    if (remote.isEmpty) throw StateError('no remote description yet');
    candidates.add(candidate.candidate);
  }

  @override
  void setMicrophone(bool isOn) => microphone = isOn;

  @override
  Future<void> setCamera(bool isOn) async {
    if (isOn && !cameraWorks) throw const NoCameraException();
    hasCamera = isOn;
  }

  @override
  Future<void> switchCamera() async {}

  @override
  Future<void> setSpeaker(bool isOn) async => speaker = isOn;

  @override
  Future<void> close() async => isClosed = true;
}

/// Opens [FakeCallLink]s, and keeps them.
class FakeCallLinks {
  final opened = <FakeCallLink>[];
  bool microphoneWorks = true;
  bool isExposed = false;
  bool cameraWorks = true;
  bool connects = true;
  bool isOnVpn = false;

  bool hidesAddress = false;
  Future<List<CallRelay>> Function() findRelays = () async => const [];

  /// What the last one was given to go through.
  List<CallRelay>? relays;

  FakeCallLink get last => opened.last;

  Future<CallLink> open({
    required bool withCamera,
    required bool wantsVideo,
    required Future<List<CallRelay>> relays,
    required bool hidesAddress,
    required void Function(CallLinkState state) onState,
    required void Function(CallCandidate candidate) onCandidate,
  }) async {
    if (!microphoneWorks) throw const NoMicrophoneException();
    if (isExposed) throw const ExposedByCallException();
    final found = this.relays = await relays;
    if (hidesAddress && found.isEmpty) throw const NoCallRelayException();
    final link = FakeCallLink(
      onState: onState,
      onCandidate: onCandidate,
      wantsVideo: wantsVideo,
      hasCamera: withCamera && cameraWorks,
      cameraWorks: cameraWorks,
      connects: connects,
      isOnVpn: isOnVpn,
    );
    opened.add(link);
    return link;
  }
}
