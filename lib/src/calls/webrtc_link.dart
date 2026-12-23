import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../config.dart';
import 'call_link.dart';
import 'call_network.dart';
import 'call_relays.dart';
import 'call_signals.dart';

class WebRtcLink implements CallLink {
  final RTCPeerConnection _connection;

  /// Holds the microphone, and names all that this device sends.
  final MediaStream _sound;

  /// Holds the camera: [_sound] itself when both were taken at once.
  MediaStream? _film;
  final RTCVideoRenderer _local;

  /// On the web, it also plays the sound.
  final RTCVideoRenderer _remote;
  final bool _wantsVideo;
  final void Function(CallCandidate candidate) _onCandidate;

  @override
  final bool isOnVpn;

  /// What the other may know of this device, null for all of it.
  final VpnAddresses? _told;

  var _isFront = true;
  var _sendsTracks = false;
  var _isClosed = false;

  /// Those found before a session description was given to the other.
  final _found = <RTCIceCandidate>[];
  var _tellsCandidates = false;
  final _gathered = Completer<void>();

  /// How long the candidates may hold back the first description. One that
  /// comes later costs a signature.
  static const _gathering = Duration(seconds: 1);

  static const _camera = {
    'facingMode': 'user',
    'width': {'ideal': 1280},
    'height': {'ideal': 720},
    'frameRate': {'ideal': 30},
  };

  /// Without them, a native connection asks for a picture in a voice call.
  static const _noConstraints = {
    'mandatory': <String, dynamic>{},
    'optional': <dynamic>[],
  };

  WebRtcLink._(
    this._connection,
    this._sound,
    this._film,
    this._local,
    this._remote,
    this._wantsVideo,
    this._onCandidate,
    this.isOnVpn,
    this._told,
  );

  /// An [OpenCallLink].
  static Future<CallLink> open({
    required bool withCamera,
    required bool wantsVideo,
    required Future<List<CallRelay>> relays,
    required bool hidesAddress,
    required void Function(CallLinkState state) onState,
    required void Function(CallCandidate candidate) onCandidate,
  }) async {
    await _ignoreLoopback();
    final stream = await _capture(withCamera: withCamera);
    final (local, remote) = (RTCVideoRenderer(), RTCVideoRenderer());
    try {
      await local.initialize();
      await remote.initialize();
      final vpn = await findVpn();
      if (vpn != null && goesAroundVpn) throw const ExposedByCallException();
      final ice = iceSettings(
        known: iceServers,
        found: await relays,
        hidesAddress: hidesAddress,
      );
      if (ice == null) throw const NoCallRelayException();
      final link = WebRtcLink._(
        await createPeerConnection({
          ...ice,
          'sdpSemantics': 'unified-plan',
          'bundlePolicy': 'max-bundle',
        }),
        stream,
        stream.getVideoTracks().isEmpty ? null : stream,
        local,
        remote,
        wantsVideo,
        onCandidate,
        vpn != null,
        hidesAddress ? VpnAddresses(const []) : vpn,
      );
      link._listen(onState);
      local.srcObject = link._film;
      return link;
    } catch (_) {
      await _release(stream);
      await local.dispose();
      await remote.dispose();
      rethrow;
    }
  }

  /// The plugin has WebRTC tell 127.0.0.1 and ::1 unless its first call says
  /// otherwise.
  static Future<void> _ignoreLoopback() async {
    if (kIsWeb) return;
    await WebRTC.initialize(
      options: {
        'networkIgnoreMask': [AdapterType.adapterTypeLoopback.name],
      },
    );
  }

  static Future<MediaStream> _capture({required bool withCamera}) async {
    try {
      return await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': withCamera ? _camera : false,
      });
    } catch (_) {
      // the plugin throws strings, which do not say what was refused
      if (withCamera) return _capture(withCamera: false);
      throw const NoMicrophoneException();
    }
  }

  static Future<void> _release(MediaStream stream) async {
    for (final track in stream.getTracks()) {
      await track.stop();
    }
    await stream.dispose();
  }

  void _listen(void Function(CallLinkState state) onState) {
    _connection
      ..onConnectionState = (state) {
        if (_isClosed) return;
        switch (state) {
          case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
            onState(CallLinkState.connected);
          case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
            onState(CallLinkState.interrupted);
          case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
            onState(CallLinkState.lost);
          default:
            break;
        }
      }
      ..onIceGatheringState = (state) {
        if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
            !_gathered.isCompleted) {
          _gathered.complete();
        }
      }
      ..onIceCandidate = (candidate) {
        if (_isClosed || (candidate.candidate ?? '').isEmpty) return;
        if (_tellsCandidates) {
          _tell(candidate);
        } else {
          _found.add(candidate);
        }
      }
      ..onTrack = (event) => unawaited(_play(event));
  }

  void _tell(RTCIceCandidate candidate) {
    final words = candidate.candidate!;
    final told = _told == null ? words : _told.withoutOthers(words);
    if (told == null) return;
    _onCandidate(
      CallCandidate(told, candidate.sdpMid, candidate.sdpMLineIndex),
    );
  }

  Future<void> _play(RTCTrackEvent event) async {
    var stream = event.streams.firstOrNull;
    if (stream == null) {
      stream = _remote.srcObject ?? await createLocalMediaStream('remote');
      await stream.addTrack(event.track);
    }
    // again for each track: on the web, it only plays those it had
    if (!_isClosed) _remote.srcObject = stream;
  }

  @override
  bool get hasCamera => _film != null;

  @override
  Widget? get localView => _film == null
      ? null
      : RTCVideoView(
          _local,
          mirror: _isFront,
          objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
        );

  @override
  Widget? get remoteView => RTCVideoView(_remote);

  /// Once the offer of the other is known, or their answer would not use the
  /// lines it holds.
  Future<void> _sendTracks() async {
    if (_sendsTracks) return;
    _sendsTracks = true;
    for (final track in [
      ..._sound.getAudioTracks(),
      ...?_film?.getVideoTracks(),
    ]) {
      await _connection.addTrack(track, _sound);
    }
  }

  @override
  Future<String> offer() async {
    if (!_sendsTracks) {
      await _sendTracks();
      if (_wantsVideo && !hasCamera) {
        await _connection.addTransceiver(
          kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
          init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
        );
      }
    }
    return _describe(await _connection.createOffer(_noConstraints));
  }

  @override
  Future<String> answer(String offer) async {
    await _connection.setRemoteDescription(
      RTCSessionDescription(offer, 'offer'),
    );
    await _sendTracks();
    return _describe(await _connection.createAnswer(_noConstraints));
  }

  /// The session description with the candidates found in time.
  Future<String> _describe(RTCSessionDescription description) async {
    await _connection.setLocalDescription(description);
    if (!_tellsCandidates) {
      await _gathered.future.timeout(_gathering, onTimeout: () {});
    }
    final sdp = (await _connection.getLocalDescription())!.sdp!;
    if (!_tellsCandidates) {
      _tellsCandidates = true;
      final late = _found.where((candidate) => !_isIn(sdp, candidate)).toList();
      // after the description
      Timer.run(() => late.forEach(_tell));
    }
    return _told?.clean(sdp) ?? sdp;
  }

  static bool _isIn(String sdp, RTCIceCandidate candidate) => sdp.contains(
    // what follows is not written the same in both
    candidate.candidate!.split(' ').take(8).join(' '),
  );

  @override
  Future<void> accept(String answer) =>
      _connection.setRemoteDescription(RTCSessionDescription(answer, 'answer'));

  @override
  Future<void> rollBack() =>
      _connection.setLocalDescription(RTCSessionDescription('', 'rollback'));

  @override
  Future<void> addCandidate(CallCandidate candidate) async {
    try {
      await _connection.addCandidate(
        RTCIceCandidate(
          candidate.candidate,
          candidate.sdpMid,
          candidate.sdpMLineIndex,
        ),
      );
    } catch (e) {
      // one way less to reach the other, not the end of the call
      debugPrint('A candidate was refused: $e');
    }
  }

  @override
  void setMicrophone(bool isOn) {
    for (final track in _sound.getAudioTracks()) {
      track.enabled = isOn;
    }
  }

  @override
  Future<void> setCamera(bool isOn) async {
    if (isOn == hasCamera) return;
    final transceiver = await _videoTransceiver();
    if (!isOn) {
      final film = _film!;
      _film = null;
      _local.srcObject = null;
      await transceiver?.sender.replaceTrack(null);
      await transceiver?.setDirection(TransceiverDirection.RecvOnly);
      for (final track in film.getVideoTracks()) {
        await track.stop();
      }
      if (!identical(film, _sound)) await film.dispose();
      return;
    }
    final MediaStream film;
    try {
      film = await navigator.mediaDevices.getUserMedia({
        'audio': false,
        'video': _camera,
      });
    } catch (_) {
      throw const NoCameraException();
    }
    if (_isClosed) return _release(film);
    final track = film.getVideoTracks().firstOrNull;
    if (track == null) {
      // iOS without a camera
      await _release(film);
      throw const NoCameraException();
    }
    _film = film;
    _isFront = true;
    _local.srcObject = film;
    if (transceiver == null) {
      await _connection.addTrack(track, _sound);
      return;
    }
    await transceiver.sender.replaceTrack(track);
    await transceiver.sender.setStreams([_sound]);
    await transceiver.setDirection(TransceiverDirection.SendRecv);
  }

  Future<RTCRtpTransceiver?> _videoTransceiver() async {
    for (final transceiver in await _connection.getTransceivers()) {
      if (transceiver.receiver.track?.kind == 'video') return transceiver;
    }
    return null;
  }

  @override
  Future<void> switchCamera() async {
    final track = _film?.getVideoTracks().firstOrNull;
    if (track != null) _isFront = await Helper.switchCamera(track);
  }

  @override
  Future<void> setSpeaker(bool isOn) async {
    if (hasEarpiece) await Helper.setSpeakerphoneOn(isOn);
  }

  /// Whether the sound may go to the ear, and the camera turn around.
  static bool get hasEarpiece =>
      !kIsWeb &&
      switch (defaultTargetPlatform) {
        TargetPlatform.android || TargetPlatform.iOS => true,
        _ => false,
      };

  @override
  Future<void> close() async {
    if (_isClosed) return;
    _isClosed = true;
    _local.srcObject = null;
    _remote.srcObject = null;
    final film = _film;
    _film = null;
    if (film != null && !identical(film, _sound)) await _release(film);
    await _release(_sound);
    await _connection.close();
    await _connection.dispose();
    await _local.dispose();
    await _remote.dispose();
  }
}
