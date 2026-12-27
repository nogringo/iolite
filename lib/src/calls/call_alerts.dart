import 'dart:async';

import 'package:dostr_core/dostr_core.dart';

import '../../l10n/app_localizations.dart';
import '../chat/chat_service.dart';
import '../profiles.dart';
import '../push/message_notifications.dart';
import 'call_sounds.dart';
import 'calls.dart';
import 'system_calls.dart';

/// Tells the user of the calls by sounds, and by notifications when iolite is
/// not before their eyes.
class CallAlerts {
  final Calls calls;
  final Profiles profiles;
  final AppLocalizations Function() l10n;
  final CallSounds sounds;

  /// Null where a call has no other life than the one of iolite.
  final SystemCalls? system;

  /// Null where the system shows none.
  final MessageNotifications? Function() notifications;

  /// Whether the user would see the call in iolite.
  final bool Function() isInFront;
  final Future<void> Function(Call call) onAnswer;

  /// Takes a call the system rings for, see [SystemCalls.listen].
  final Future<bool> Function(CallNote note, Nip01Event? wrap) onRing;

  CallAlerts({
    required this.calls,
    required this.profiles,
    required this.l10n,
    required this.sounds,
    required this.system,
    required this.notifications,
    required this.isInFront,
    required this.onAnswer,
    required this.onRing,
  }) {
    calls.addListener(update);
    system?.listen(
      onAnswer: _answer,
      onHangUp: (note) {
        final call = calls.current;
        return call?.id == note.id
            ? calls.hangUp(call!)
            : calls.refuse(note.me, note.peer, note.id);
      },
      onRing: onRing,
      onMicrophone: (note, isOn) {
        final call = _currentOf(note);
        if (call != null) calls.setMicrophone(call, isOn);
      },
      onSpeaker: (note, isOn) {
        final call = _currentOf(note);
        if (call != null) unawaited(calls.setSpeaker(call, isOn));
      },
    );
  }

  Call? _currentOf(CallNote note) =>
      calls.current?.id == note.id ? calls.current : null;

  Call? _call;

  /// Who calls or is called, once it is known.
  String? _name;
  String? _identity;
  String? _conversationId;

  /// Whether a notification was shown for the ringing of [_call].
  var _isNotified = false;

  /// What [system] was last told.
  Object? _held;

  /// The call the user answered in a notification that outlived iolite. It
  /// rings again once the relay gives it back.
  CallNote? get answered => _answered;
  CallNote? _answered;

  Future<void> _answer(CallNote note) async {
    final call = calls.current;
    if (call?.id == note.id) return onAnswer(call!);
    _answered = note;
    calls.expect(note.id);
  }

  /// For [Calls.onRing].
  Future<void> ring(ChatService chat, Call call) async {
    if (call.id == _answered?.id) {
      _answered = null;
      unawaited(onAnswer(call));
    }
    final notifications = this.notifications();
    if (notifications == null) return;
    final name = await notifications.nameOf(call.peer, chat);
    final identity = notifications.hasSeveralIdentities()
        ? await notifications.nameOf(call.me, chat)
        : null;
    if (!identical(call, calls.current)) return;
    _name = name;
    _identity = identity;
    _conversationId = chat.heldWith(call.peer)?.id;
    update();
  }

  /// For [Calls.onGone].
  Future<void> withdraw(
    ChatService chat,
    String callId, {
    String? missedFrom,
  }) async {
    final ringing = await system?.ringing();
    if (ringing == null || ringing.id != callId || ringing.me != chat.me) {
      return;
    }
    await system!.settle(ringing);
    final notifications = this.notifications();
    if (missedFrom != ringing.peer || notifications == null) return;
    await notifications.showMissedCall(
      chat.me,
      peer: ringing.peer,
      name: await notifications.nameOf(ringing.peer, chat),
      isVideo: ringing.isVideo,
      conversationId: chat.heldWith(ringing.peer)?.id,
    );
  }

  /// Follows the call, and whether [isInFront].
  void update() {
    final call = calls.current;
    if (!identical(call, _call)) {
      _clear();
      _call = call;
      _name = _identity = _conversationId = null;
      if (call != null && !call.isIncoming) unawaited(_findName(call));
    }
    unawaited(sounds.play(_soundOf(call)));
    if (call == null) return;
    switch (call.phase) {
      case CallPhase.ringing:
        _notify(call);
      case CallPhase.ended:
        _clear();
        if (call.end == CallEnd.missed) _tellMissed(call);
      default:
        _stopNotifying(call);
        _hold(call);
    }
  }

  CallSound? _soundOf(Call? call) => switch (call) {
    _ when system?.leads ?? false => null,
    // a notification of Android rings by itself
    Call(phase: CallPhase.ringing, isSilent: false)
        when system == null || isInFront() && !_isNotified =>
      CallSound.ring,
    Call(phase: CallPhase.offering, isDelivered: true) => CallSound.ringback,
    _ => null,
  };

  Future<void> _findName(Call call) async {
    final name = call.peerName ?? (await profiles.of(call.peer))?.name;
    if (!identical(call, _call)) return;
    _name = name;
    update();
  }

  static CallNote _noteOf(Call call) =>
      (id: call.id, me: call.me, peer: call.peer, isVideo: call.isVideo);

  void _notify(Call call) {
    final name = _name;
    if (_isNotified || name == null || call.isSilent) return;
    if (isInFront() && !(system?.leads ?? false)) return;
    _isNotified = true;
    final l10n = this.l10n();
    if (system case final system?) {
      unawaited(
        system.ring(
          _noteOf(call),
          name: name,
          text: call.isVideo ? l10n.videoCall : l10n.voiceCall,
          channelName: l10n.calls,
          lasts: calls.delays.ringing,
          identity: _identity,
        ),
      );
      return;
    }
    unawaited(
      notifications()?.showCall(
        call.me,
        name: name,
        isVideo: call.isVideo,
        conversationId: _conversationId,
      ),
    );
  }

  void _stopNotifying(Call call) {
    if (!_isNotified) return;
    _isNotified = false;
    // [SystemCalls.hold] takes its place
    if (system == null) unawaited(notifications()?.clearCall(call.me));
  }

  /// The microphone may be taken, so the system lets iolite keep it.
  void _hold(Call call) {
    final system = this.system;
    if (system == null) return;
    if (!call.isOpen && !system.leads) {
      if (_held == null) unawaited(system.settle(_noteOf(call)));
      _held ??= '';
      return;
    }
    final l10n = this.l10n();
    final name = _name ?? shortNpub(call.peer);
    final atEar = !call.speakerOn && !call.cameraOn && !call.peerSendsVideo;
    final ringsBack = call.phase == CallPhase.offering && call.isDelivered;
    final state = (
      (name, call.cameraOn, atEar, call.connectedAt),
      system.leads ? (call.microphoneOn, call.speakerOn, ringsBack) : null,
    );
    if (state == _held) return;
    _held = state;
    unawaited(
      system.hold(
        _noteOf(call),
        name: name,
        text: call.isVideo ? l10n.videoCall : l10n.voiceCall,
        channelName: l10n.calls,
        hasCamera: call.cameraOn,
        atEar: atEar,
        microphoneOn: call.microphoneOn,
        speakerOn: call.speakerOn,
        ringsBack: ringsBack,
        connectedAt: call.connectedAt,
      ),
    );
  }

  void _clear() {
    final call = _call;
    if (call == null) return;
    // CallKit may ring before iolite says so
    if (_isNotified || _held != null || (system?.leads ?? false)) {
      unawaited(system?.clear(_noteOf(call)));
    }
    _stopNotifying(call);
    _held = null;
  }

  void _tellMissed(Call call) {
    final name = _name;
    if (name == null || call.isSilent) return;
    unawaited(
      notifications()?.showMissedCall(
        call.me,
        peer: call.peer,
        name: name,
        isVideo: call.isVideo,
        conversationId: _conversationId,
      ),
    );
    // once
    _name = null;
  }
}
