import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:flutter/foundation.dart';
import 'package:iolite/src/calls/call_signals.dart';
import 'package:iolite/src/calls/calls.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/chat_store.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

import 'fake_call_link.dart';

const _signers = Bip340SignerFactory();

/// As much of a chat as an incoming call asks for. It reaches no relay.
class FakeCallChat implements ChatService {
  final NostrSigner _me = _signers.createWithNewKeyPair();
  final NostrSigner friend = _signers.createWithNewKeyPair();
  var isFriendMuted = false;

  /// The name the user gave [friend].
  String? friendName;

  @override
  late final ChatStore store = ChatStore(SqliteLocalStore.inMemory());

  @override
  String get me => _me.publicKey;

  @override
  NostrSigner get uncachedIdentity => _me;

  @override
  Set<String> get known => {friend.publicKey};

  @override
  bool isBlocked(String pubkey) => false;

  @override
  String? nameGivenTo(String pubkey) =>
      pubkey == friend.publicKey ? friendName : null;

  @override
  Conversation? heldWith(String pubkey) => Conversation('held', {me, pubkey});

  @override
  bool isMuted(String conversationId) => isFriendMuted;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Everyone is called [name].
class NamedAll extends ChangeNotifier implements Profiles {
  final String name;
  NamedAll(this.name);

  @override
  Profile? known(String pubkey) => Profile(name: name);

  @override
  Future<Profile?> of(String pubkey) async => known(pubkey);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Calls fakeCallsOf(
  FakeCallChat chat,
  FakeCallLinks links, {
  Future<void> Function(ChatService chat, Call call)? onRing,
  Future<void> Function(ChatService chat, String callId, {String? missedFrom})?
  onGone,
}) => Calls(
  withChat: (_, _) async => false,
  openLink: links.open,
  findRelays: (_) async => const [],
  hasNoWayBack: (_) async => false,
  hidesAddress: () => links.hidesAddress,
  signerFactory: _signers,
  verifier: Bip340EventVerifier(),
  onRing: onRing,
  onGone: onGone,
);

var _count = 0;

/// The friend of [chat] tells [calls] one step of the call [callId].
Future<void> tellFrom(
  FakeCallChat chat,
  Calls calls,
  CallSignalKind kind, {
  String? callId,
  bool isVideo = false,
}) async {
  final signed = await chat.friend.sign(
    callEvent(
      kind,
      sender: chat.friend.publicKey,
      recipient: chat.me,
      callId: callId ?? 'call-${_count++}',
      content: isVideo
          ? 'v=0\r\nm=audio 9 X 1\r\nm=video 9 X 2\r\n'
          : 'v=0\r\nm=audio 9 X 1\r\n',
      isVideo: isVideo,
    ),
  );
  final (:event, key: _) = await wrapCallEvent(
    signed,
    recipient: chat.me,
    signerFactory: _signers,
  );
  await calls.receive(chat, event);
}
