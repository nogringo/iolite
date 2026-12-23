import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';

import '../chat/wrap_keys.dart';

/// The ephemeral gift wrap of what two devices tell each other to set up a
/// call (NIP-AC, https://github.com/nostr-protocol/nips/pull/2301). It holds
/// the signed event itself, without a seal.
const kCallWrapKind = 21059;

enum CallSignalKind {
  offer(25050, 'WebRTC call offer'),
  answer(25051, 'WebRTC call answer'),
  candidate(25052, 'WebRTC ICE candidate'),
  hangup(25053, 'WebRTC call hangup'),
  reject(25054, 'WebRTC call rejection'),
  renegotiate(25055, 'WebRTC call renegotiation');

  final int kind;

  /// NIP-31.
  final String alt;

  const CallSignalKind(this.kind, this.alt);

  static CallSignalKind? of(int kind) {
    for (final value in values) {
      if (value.kind == kind) return value;
    }
    return null;
  }
}

/// What a [CallSignalKind.reject] says when the other is on another call.
const kBusy = 'busy';

/// One step of a call, as it came.
class CallSignal {
  final String id;
  final CallSignalKind kind;
  final String sender;
  final String callId;

  /// Everyone the call is with, but for [sender].
  final Set<String> recipients;

  /// The session description, the candidate or the reason.
  final String content;

  /// In seconds.
  final int createdAt;

  /// Only an offer says it.
  final bool isVideo;

  const CallSignal({
    required this.id,
    required this.kind,
    required this.sender,
    required this.callId,
    required this.recipients,
    required this.content,
    required this.createdAt,
    required this.isVideo,
  });

  static CallSignal? tryFrom(Nip01Event event) {
    final kind = CallSignalKind.of(event.kind);
    final callId = _valuesOf(event, 'call-id').firstOrNull;
    if (kind == null || callId == null || callId.isEmpty) return null;
    return CallSignal(
      id: event.id,
      kind: kind,
      sender: event.pubkey,
      callId: callId,
      recipients: _valuesOf(event, 'p').toSet(),
      content: event.content,
      createdAt: event.createdAt,
      isVideo: _valuesOf(event, 'call-type').firstOrNull == 'video',
    );
  }

  static Iterable<String> _valuesOf(Nip01Event event, String name) => [
    for (final tag in event.tags)
      if (tag case [final first, final value, ...] when first == name) value,
  ];
}

/// Where a device can be reached, as WebRTC says it.
class CallCandidate {
  final String candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;

  const CallCandidate(this.candidate, this.sdpMid, this.sdpMLineIndex);

  static CallCandidate? tryParse(String content) {
    final Object? json;
    try {
      json = jsonDecode(content);
    } on FormatException {
      return null;
    }
    return switch (json) {
      {'candidate': final String candidate} => CallCandidate(
        candidate,
        switch (json['sdpMid']) {
          final String mid => mid,
          _ => null,
        },
        switch (json['sdpMLineIndex']) {
          final num index => index.toInt(),
          _ => null,
        },
      ),
      _ => null,
    };
  }

  String toContent() => jsonEncode({
    'candidate': candidate,
    'sdpMid': sdpMid,
    'sdpMLineIndex': sdpMLineIndex,
  });
}

/// The event that tells [recipient] one step of the call [callId], to sign.
Nip01Event callEvent(
  CallSignalKind kind, {
  required String sender,
  required String recipient,
  required String callId,
  String content = '',
  bool isVideo = false,
}) => Nip01Event(
  pubkey: sender,
  kind: kind.kind,
  tags: [
    ['p', recipient],
    ['call-id', callId],
    if (kind == CallSignalKind.offer)
      ['call-type', isVideo ? 'video' : 'voice'],
    ['alt', kind.alt],
  ],
  content: content,
);

/// [signed] encrypted for [recipient] by a key made for it. Dated from now: a
/// relay may refuse an ephemeral event that is a minute old.
Future<KeyedWrap> wrapCallEvent(
  Nip01Event signed, {
  required String recipient,
  required LocalSignerFactory signerFactory,
}) async {
  final key = signerFactory.createWithNewKeyPair();
  final wrap = await key.sign(
    Nip01Event(
      pubkey: key.publicKey,
      kind: kCallWrapKind,
      tags: [
        ['p', recipient],
      ],
      content: await key.encryptNip44(
        plaintext: signed.toJsonString(),
        recipientPubkey: recipient,
      ),
    ),
  );
  return (event: wrap, key: key);
}

/// What [wrap] tells the holder of [signer], null when it holds no step of a
/// call or one its author did not sign. Throws what [signer] throws.
Future<CallSignal?> openCallWrap(
  Nip01Event wrap, {
  required NostrSigner signer,
  required EventVerifier verifier,
}) async {
  if (wrap.kind != kCallWrapKind) return null;
  final Object? json;
  try {
    json = jsonDecode(
      await signer.decryptNip44(
        ciphertext: wrap.content,
        senderPubkey: wrap.pubkey,
      ),
    );
  } on FormatException {
    return null;
  }
  final event = Nip01Event.tryFromJson(json);
  if (event == null || event.sig == null || !event.hasValidId) return null;
  final signal = CallSignal.tryFrom(event);
  return signal != null && await verifier.verify(event) ? signal : null;
}

/// Whether who wrote the session description [sdp] sends a picture.
bool sendsVideo(String sdp) {
  final sections = sdp.split(RegExp(r'^m=', multiLine: true)).skip(1);
  return sections.any(
    (section) =>
        section.startsWith('video ') &&
        !section.startsWith('video 0 ') &&
        !RegExp(
          r'^a=(recvonly|inactive)\s*$',
          multiLine: true,
        ).hasMatch(section),
  );
}
