import 'dart:async';
import 'dart:math';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Widget;

import '../chat/chat_service.dart';
import '../chat/relay_watch.dart';
import '../publish_refusals.dart';
import 'call_link.dart';
import 'call_relays.dart';
import 'call_signals.dart';

enum CallPhase {
  /// Someone calls, and the user did not answer yet.
  ringing,

  /// The user calls, and the other did not answer yet.
  offering,
  connecting,
  connected,
  ended,
}

enum CallEnd {
  hungUp,

  /// The other gave up before the user answered, or nobody answered here.
  missed,
  declined,
  busy,
  noAnswer,

  /// The user answered or declined on another of their devices.
  answeredElsewhere,
  declinedElsewhere,

  /// The other does not say where they receive messages.
  unreachable,

  /// The relays where the other receives messages take no calls.
  takesNoCalls,

  /// The other calls, and the answer of the user cannot reach them.
  answerRefused,

  /// The relays where the user receives messages take no calls: no answer could
  /// come back.
  noWayBack,

  /// No relay took the offer.
  notDelivered,
  noMicrophone,

  /// It would have told the address that the VPN of the user hides.
  exposed,

  /// It would have told the address that the user hides.
  noRelay,

  /// The two devices did not find a way to each other, or lost it.
  lost;

  bool get isFailure => switch (this) {
    unreachable ||
    takesNoCalls ||
    answerRefused ||
    noWayBack ||
    notDelivered ||
    noMicrophone ||
    exposed ||
    noRelay ||
    lost => true,
    _ => false,
  };
}

/// What became of a step of a call.
enum _Delivery {
  taken,

  /// The recipient does not say where they receive messages.
  nowhere,

  /// A relay takes calls, and the recipient was not listening there.
  unheard,

  /// The relays of the recipient take no calls.
  refused,

  /// It did not reach a relay, or one that may take it later.
  lost,
}

/// How long each step of a call may last. Tests make them shorter.
class CallDelays {
  final Duration ringing;
  final Duration connecting;

  /// For the end of a call to stay on the screen.
  final Duration ended;

  /// The same, when there is something to read about it.
  final Duration failed;

  /// For a relay to take a signal.
  final Duration delivery;

  /// To find who may carry the call. It begins without them after that.
  final Duration relays;

  /// The same, when the call cannot do without them.
  final Duration neededRelays;

  /// For the relays to give a call that the system already rings for.
  final Duration arrival;

  const CallDelays({
    this.ringing = const Duration(seconds: 60),
    this.connecting = const Duration(seconds: 30),
    this.ended = const Duration(seconds: 3),
    this.failed = const Duration(seconds: 12),
    this.delivery = const Duration(seconds: 8),
    this.relays = const Duration(seconds: 6),
    this.neededRelays = const Duration(seconds: 25),
    this.arrival = const Duration(seconds: 15),
  });
}

/// A call between the identity [me] and [peer].
class Call {
  final String id;
  final String me;
  final String peer;

  /// The name the user gave [peer], null without one.
  final String? peerName;
  final bool isIncoming;

  /// Whether it began as a video call.
  final bool isVideo;

  /// The user silenced the conversation with [peer].
  final bool isSilent;

  /// What an incoming call proposes.
  final String? _offer;

  Call._({
    required this.id,
    required this.me,
    required this.peer,
    required this.peerName,
    required this.isIncoming,
    required this.isVideo,
    this.isSilent = false,
    this._offer,
  }) : _phase = isIncoming ? CallPhase.ringing : CallPhase.offering,
       _speakerOn = isVideo;

  /// The name the user gave [pubkey], when it is the one of [peer].
  String? nameGivenTo(String pubkey) => pubkey == peer ? peerName : null;

  CallPhase get phase => _phase;
  CallPhase _phase;

  bool get isOver => _phase == CallPhase.ended;

  /// Why it is over.
  CallEnd? get end => _end;
  CallEnd? _end;

  DateTime? get connectedAt => _connectedAt;
  DateTime? _connectedAt;

  /// The devices lost each other, maybe for a moment.
  bool get isInterrupted => _interrupted;
  var _interrupted = false;

  bool get microphoneOn => _microphoneOn;
  var _microphoneOn = true;

  bool get speakerOn => _speakerOn;
  bool _speakerOn;

  bool get cameraOn => _link?.hasCamera ?? false;

  /// The camera was asked for, and the system or the user refused it.
  bool get cameraRefused => _cameraRefused;
  var _cameraRefused = false;

  /// Whether it had to go through the VPN of the user.
  bool get isOnVpn => _isOnVpn;
  var _isOnVpn = false;

  /// Whether the other sends a picture.
  bool get peerSendsVideo => _peerSendsVideo;
  var _peerSendsVideo = false;

  Widget? get localView => _link?.localView;
  Widget? get remoteView => _peerSendsVideo ? _link?.remoteView : null;

  CallLink? _link;
  Timer? _timer;

  /// What the other proposed was not answered yet, or the other way around: a
  /// new proposal has to wait.
  var _awaitsAnswer = false;
  var _mustRenegotiate = false;

  /// Those that came before the link could take them.
  final _candidates = <CallCandidate>[];
  var _takesCandidates = false;

  /// The steps of the link, one after the other.
  Future<void> _steps = Future.value();

  /// The signals to the other, one after the other.
  Future<void> _signals = Future.value();

  /// Whether the other may know of the call.
  var _wasSent = false;

  /// Whether a relay took the offer.
  bool get isDelivered => _isDelivered;
  var _isDelivered = false;

  /// Whether it has the microphone.
  bool get isOpen => _link != null;
}

/// The calls of this device, one at a time (NIP-AC, see [CallSignalKind]).
/// Only those the user knows make it ring. The others get no answer, or they
/// would learn that the user is there.
class Calls extends ChangeNotifier {
  /// Runs an action with the chat of an identity. False when there is none.
  final Future<bool> Function(
    String pubkey,
    Future<void> Function(ChatService chat) action,
  )
  withChat;
  final OpenCallLink openLink;

  /// Finds the servers that may carry a call of a chat.
  final Future<List<CallRelay>> Function(ChatService chat) findRelays;

  /// Whether no answer can reach the identity of a chat.
  final Future<bool> Function(ChatService chat) hasNoWayBack;

  /// Whether the other must not learn the address of this device.
  final bool Function() hidesAddress;
  final LocalSignerFactory signerFactory;
  final EventVerifier verifier;

  /// Tells the user that a call rings. The chat is only there for that time.
  final Future<void> Function(ChatService chat, Call call)? onRing;

  /// Tells that a call this device does not hold is over, given up by
  /// [missedFrom] or settled on another device. A notification of it may have
  /// outlived iolite.
  final Future<void> Function(
    ChatService chat,
    String callId, {
    String? missedFrom,
  })?
  onGone;
  final CallDelays delays;

  /// NIP-AC: how old a signal may be, in seconds.
  static const _staleAfter = 20;

  /// How long an iolite-server keeps a wrap for a phone that wakes up.
  static const _wrapsStay = 60;

  /// How many events are remembered, not to take one twice.
  static const _maxRemembered = 500;

  Calls({
    required this.withChat,
    required this.openLink,
    required this.findRelays,
    required this.hasNoWayBack,
    required this.hidesAddress,
    required this.signerFactory,
    required this.verifier,
    this.onRing,
    this.onGone,
    this.delays = const CallDelays(),
  });

  /// The call going on, or the one that just ended.
  Call? get current => _current;
  Call? _current;

  /// Whether another call has to wait.
  bool get isBusy => _current?.isOver == false;

  final _random = Random.secure();
  final _wraps = <String>{};
  final _seen = <String>{};

  /// The calls that ended, as [_nameOf] names them. The end of one may come
  /// before its offer.
  final _over = <String>{};

  /// The candidates of calls that did not ring yet, as [_nameOf] names them.
  final _early = <String, List<CallCandidate>>{};

  /// The call that [expect] waits for.
  String? _expected;

  ChatService? _chat;
  RelayWatch? _watch;
  List<RelayUrl> _watched = const [];
  var _disposed = false;

  /// Listens for the calls to the identity of [chat], and for no other.
  void follow(ChatService chat) {
    unfollow();
    _chat = chat..addListener(_listen);
    _listen();
  }

  void unfollow() {
    _chat?.removeListener(_listen);
    _chat = null;
    _watched = const [];
    unawaited(_watch?.close());
    _watch = null;
  }

  void _listen() {
    final chat = _chat!;
    final relays = chat.wrapRelays;
    if (listEquals(relays, _watched)) return;
    _watched = relays;
    unawaited(_watch?.close());
    _watch = RelayWatch(
      relayManager: chat.relayManager,
      reqs: chat.reqs,
      relays: relays,
      filter: Filter(
        kinds: [kCallWrapKind],
        pTags: [chat.me],
        since: _now() - _wrapsStay,
      ),
      auth: AuthPolicy.allow(chat.identity),
      onEvent: (event) => unawaited(receive(chat, event)),
    )..open();
  }

  /// Asks again for the call [callId], and takes it even old: the user already
  /// answered it, in a notification that outlived iolite.
  void expect(String callId) {
    if (isBusy) return;
    _expected = callId;
    _wraps.clear();
    _seen.clear();
    if (_chat case final chat?) follow(chat);
  }

  /// Takes the call [callId] to the identity of [chat], which the system
  /// already rings for, and listens for what follows. Without [wrap], its
  /// relays have the offer. False when nothing has to ring.
  Future<bool> take(ChatService chat, String callId, Nip01Event? wrap) async {
    bool isHere() => _current?.id == callId;
    if (!isHere() && !isBusy) {
      if (!identical(chat, _chat)) unfollow();
      expect(callId);
      if (_chat == null) follow(chat);
    }
    if (wrap != null) await receive(chat, wrap);
    if (!isHere() && !isBusy) {
      bool isKnown() =>
          isHere() || _over.any((name) => name.endsWith(':$callId'));
      await _until(isKnown).timeout(delays.arrival, onTimeout: () {});
    }
    return isHere() && !_current!.isOver;
  }

  /// Completes once the user answered the call [callId], or it is over.
  Future<void> settled(String callId) => _until(
    () => _current?.id != callId || _current!.phase != CallPhase.ringing,
  );

  Future<void> _until(bool Function() isSo) {
    if (isSo()) return Future.value();
    final done = Completer<void>();
    void look() {
      if (!isSo()) return;
      removeListener(look);
      done.complete();
    }

    addListener(look);
    return done.future;
  }

  /// The network may be back.
  void wake() => _watch?.retryNow();

  /// Takes [wrap], which came to the identity of [chat].
  Future<void> receive(ChatService chat, Nip01Event wrap) async {
    if (wrap.createdAt < _now() - _wrapsStay || !_remember(_wraps, wrap.id)) {
      return;
    }
    final CallSignal? signal;
    try {
      signal = await openCallWrap(
        wrap,
        signer: chat.uncachedIdentity,
        verifier: verifier,
      );
    } on Exception {
      // the signer refused or did not answer: the caller will call again
      return;
    }
    if (_disposed || signal == null || !_remember(_seen, signal.id)) return;
    await _take(chat, signal);
  }

  static bool _remember(Set<String> ids, String id) {
    if (!ids.add(id)) return false;
    if (ids.length > _maxRemembered) ids.remove(ids.first);
    return true;
  }

  static String _nameOf(String me, String peer, String callId) =>
      '$me:$peer:$callId';

  Future<void> _take(ChatService chat, CallSignal signal) async {
    final CallSignal(:kind, :sender, :callId, :content) = signal;
    final call = _current;
    final isCurrent =
        call != null && !call.isOver && call.me == chat.me && call.id == callId;
    // an old one cannot start a call, but still ends one: a phone that was
    // asleep would ring for nothing
    if (!isCurrent &&
        callId != _expected &&
        signal.createdAt < _now() - _staleAfter) {
      return;
    }

    if (sender == chat.me) {
      if (!isCurrent) return _takeOwn(chat, signal);
      if (call.phase != CallPhase.ringing) return;
      if (kind == CallSignalKind.answer) _finish(call, .answeredElsewhere);
      if (kind == CallSignalKind.reject) _finish(call, .declinedElsewhere);
      return;
    }
    if (!isCurrent) return _takeOther(chat, signal);
    if (sender != call.peer) return;

    switch (kind) {
      case CallSignalKind.offer:
        break;
      case CallSignalKind.answer:
        await _step(call, () => _takeAnswer(call, content));
      case CallSignalKind.candidate:
        final candidate = CallCandidate.tryParse(content);
        if (candidate != null) {
          await _step(call, () => _takeCandidate(call, candidate));
        }
      case CallSignalKind.hangup:
        _finish(call, call.phase == .ringing ? .missed : .hungUp);
      case CallSignalKind.reject:
        if (call.phase != .offering) return;
        _finish(call, content == kBusy ? .busy : .declined);
      case CallSignalKind.renegotiate:
        await _step(call, () => _takeRenegotiation(call, content));
    }
  }

  /// What another device of the user did with a call that did not ring here,
  /// or no more.
  Future<void> _takeOwn(ChatService chat, CallSignal signal) async {
    final CallSignal(:kind, :callId) = signal;
    if (kind != CallSignalKind.answer && kind != CallSignalKind.reject) return;
    _remember(_over, _nameOf(chat.me, chat.me, callId));
    notifyListeners();
    await onGone?.call(chat, callId);
  }

  /// A signal of another call than the current one.
  Future<void> _takeOther(ChatService chat, CallSignal signal) async {
    final CallSignal(:sender, :callId, :content) = signal;
    if (!mayRing(chat, sender)) return;
    final name = _nameOf(chat.me, sender, callId);
    switch (signal.kind) {
      case CallSignalKind.hangup:
        _early.remove(name);
        _remember(_over, name);
        notifyListeners();
        await onGone?.call(chat, callId, missedFrom: sender);
      case CallSignalKind.candidate:
        final candidate = CallCandidate.tryParse(content);
        if (candidate == null || _over.contains(name)) return;
        if (_early.length >= 20) _early.remove(_early.keys.first);
        final early = _early[name] ??= [];
        if (early.length < 50) early.add(candidate);
      case CallSignalKind.offer:
        // iolite has no group calls
        if (signal.recipients.length != 1 || !_remember(_over, name)) return;
        if (_over.contains(_nameOf(chat.me, chat.me, callId))) return;
        if (isBusy) {
          await _tell(
            chat,
            sender,
            CallSignalKind.reject,
            callId: callId,
            content: kBusy,
          );
          return;
        }
        final conversation = chat.heldWith(sender);
        final call = Call._(
          id: callId,
          me: chat.me,
          peer: sender,
          peerName: chat.nameGivenTo(sender),
          isIncoming: true,
          isVideo: signal.isVideo,
          isSilent: conversation != null && chat.isMuted(conversation.id),
          offer: content,
        );
        call
          .._peerSendsVideo = sendsVideo(content)
          .._wasSent = true
          .._candidates.addAll(_early.remove(name) ?? const []);
        _begin(call);
        call._timer = Timer(delays.ringing, () => _finish(call, .missed));
        await onRing?.call(chat, call);
      default:
        break;
    }
  }

  /// Whether a call from [pubkey] rings: a stranger cannot make it.
  static bool mayRing(ChatService chat, String pubkey) =>
      chat.known.contains(pubkey) && !chat.isBlocked(pubkey);

  /// Calls [peer]. Does nothing during another call.
  Future<void> start(
    ChatService chat,
    String peer, {
    required bool isVideo,
  }) async {
    if (isBusy) return;
    final call = Call._(
      id: _newId(),
      me: chat.me,
      peer: peer,
      peerName: chat.nameGivenTo(peer),
      isIncoming: false,
      isVideo: isVideo,
    );
    _begin(call);
    call._awaitsAnswer = true;
    unawaited(_checkWayBack(chat, call));
    await _step(call, () async {
      if (!await _open(call, withCamera: isVideo)) return;
      final offer = await call._link!.offer();
      if (call.isOver) return;
      call._wasSent = true;
      final delivery = await _signal(
        call,
        CallSignalKind.offer,
        content: offer,
      );
      if (call.phase != .offering) return;
      switch (delivery) {
        case _Delivery.nowhere:
          _finish(call, .unreachable);
        case _Delivery.unheard:
          _finish(call, .noAnswer);
        case _Delivery.refused:
          _finish(call, .takesNoCalls);
        case _Delivery.lost:
          _finish(call, .notDelivered);
        case _Delivery.taken:
          call._isDelivered = true;
          notifyListeners();
          call._timer = Timer(delays.ringing, () {
            unawaited(_signal(call, CallSignalKind.hangup));
            _finish(call, .noAnswer);
          });
      }
    });
  }

  /// Ends [call] once it is known that no answer can come. The call does not
  /// wait for it: the first check of a relay takes a while.
  Future<void> _checkWayBack(ChatService chat, Call call) async {
    if (!await hasNoWayBack(chat) || call.phase != .offering) return;
    if (call._wasSent) unawaited(_signal(call, CallSignalKind.hangup));
    _finish(call, .noWayBack);
  }

  /// Answers [call]. The camera is only taken for a video call, [withCamera].
  Future<void> accept(Call call, {bool withCamera = true}) async {
    if (call.phase != .ringing) return;
    call._phase = .connecting;
    call._timer?.cancel();
    notifyListeners();
    await _step(call, () async {
      if (!await _open(call, withCamera: call.isVideo && withCamera)) {
        unawaited(_signal(call, CallSignalKind.reject));
        return;
      }
      final answer = await call._link!.answer(call._offer!);
      if (call.isOver) return;
      _expectConnection(call);
      unawaited(_sendAnswer(call, answer));
      // the other devices of the user stop ringing
      unawaited(
        _signal(call, CallSignalKind.answer, content: answer, to: call.me),
      );
      await _takeKeptCandidates(call);
    });
  }

  Future<void> _sendAnswer(Call call, String answer) async {
    final delivery = await _signal(
      call,
      CallSignalKind.answer,
      content: answer,
    );
    if (call.phase != .connecting) return;
    if (delivery case _Delivery.refused || _Delivery.nowhere) {
      _finish(call, .answerRefused);
    }
  }

  /// Ends [call], whatever its phase.
  Future<void> hangUp(Call call) async {
    if (call.isOver) return;
    if (call.phase == .ringing) {
      final told = [
        _signal(call, CallSignalKind.reject),
        _signal(call, CallSignalKind.reject, to: call.me),
      ];
      _finish(call, .declined);
      await Future.wait(told);
      return;
    }
    final told = call._wasSent ? _signal(call, CallSignalKind.hangup) : null;
    _finish(call, .hungUp);
    await told;
  }

  /// Declines the call [callId] of [peer] to [me], which rang before iolite was
  /// last stopped.
  Future<void> refuse(String me, String peer, String callId) async {
    _remember(_over, _nameOf(me, peer, callId));
    notifyListeners();
    await withChat(
      me,
      (chat) => Future.wait([
        for (final to in [peer, me])
          _tell(chat, to, CallSignalKind.reject, callId: callId),
      ]),
    );
  }

  void setMicrophone(Call call, bool isOn) {
    call._microphoneOn = isOn;
    call._link?.setMicrophone(isOn);
    notifyListeners();
  }

  Future<void> setSpeaker(Call call, bool isOn) async {
    call._speakerOn = isOn;
    notifyListeners();
    await call._link?.setSpeaker(isOn);
  }

  Future<void> switchCamera(Call call) => _step(call, () async {
    await call._link?.switchCamera();
    notifyListeners();
  });

  Future<void> setCamera(Call call, bool isOn) => _step(call, () async {
    final link = call._link;
    if (link == null || link.hasCamera == isOn) return;
    call._cameraRefused = false;
    try {
      await link.setCamera(isOn);
    } on NoCameraException {
      call._cameraRefused = true;
      notifyListeners();
      return;
    }
    if (call.isOver) return;
    notifyListeners();
    await _renegotiate(call);
  });

  void _begin(Call call) {
    _current?._timer?.cancel();
    _current = call;
    notifyListeners();
  }

  /// Takes the microphone and the camera. False when the call ended, maybe
  /// for want of a microphone.
  Future<bool> _open(Call call, {required bool withCamera}) async {
    final hidesAddress = this.hidesAddress();
    final CallLink link;
    try {
      link = await openLink(
        withCamera: withCamera,
        wantsVideo: call.isVideo,
        relays: _relaysOf(
          call,
          within: hidesAddress ? delays.neededRelays : delays.relays,
        ),
        hidesAddress: hidesAddress,
        onState: (state) => _onLinkState(call, state),
        onCandidate: (candidate) => unawaited(
          _signal(
            call,
            CallSignalKind.candidate,
            content: candidate.toContent(),
          ),
        ),
      );
    } on NoMicrophoneException {
      _finish(call, .noMicrophone);
      return false;
    } on ExposedByCallException {
      _finish(call, .exposed);
      return false;
    } on NoCallRelayException {
      _finish(call, .noRelay);
      return false;
    }
    if (call.isOver || _disposed) {
      await link.close();
      return false;
    }
    call
      .._link = link
      .._isOnVpn = link.isOnVpn
      .._cameraRefused = withCamera && !link.hasCamera;
    link.setMicrophone(call._microphoneOn);
    unawaited(link.setSpeaker(call._speakerOn));
    notifyListeners();
    return true;
  }

  Future<List<CallRelay>> _relaysOf(
    Call call, {
    required Duration within,
  }) async {
    var found = const <CallRelay>[];
    try {
      await withChat(
        call.me,
        (chat) async => found = await findRelays(chat),
      ).timeout(within);
    } on Exception catch (e) {
      debugPrint('No server carries the call: $e');
    }
    return found;
  }

  Future<void> _takeAnswer(Call call, String answer) async {
    final link = call._link;
    if (link == null || !call._awaitsAnswer) return;
    await link.accept(answer);
    if (call.isOver) return;
    call._awaitsAnswer = false;
    call._peerSendsVideo = sendsVideo(answer);
    await _takeKeptCandidates(call);
    if (call.phase == .offering) {
      call._phase = .connecting;
      _expectConnection(call);
    }
    notifyListeners();
    if (call._mustRenegotiate) await _renegotiate(call);
  }

  Future<void> _takeRenegotiation(Call call, String offer) async {
    final link = call._link;
    if (link == null || !call._takesCandidates) return;
    if (call._awaitsAnswer) {
      // NIP-AC: both proposed at once, and the higher pubkey wins
      if (call.me.compareTo(call.peer) > 0) return;
      await link.rollBack();
      call._awaitsAnswer = false;
      call._mustRenegotiate = true;
    }
    final answer = await link.answer(offer);
    if (call.isOver) return;
    call._peerSendsVideo = sendsVideo(offer);
    notifyListeners();
    unawaited(_signal(call, CallSignalKind.answer, content: answer));
    if (call._mustRenegotiate) await _renegotiate(call);
  }

  /// Proposes what this device sends now, once the other answered what was
  /// proposed before.
  Future<void> _renegotiate(Call call) async {
    if (call._awaitsAnswer) {
      call._mustRenegotiate = true;
      return;
    }
    call
      .._mustRenegotiate = false
      .._awaitsAnswer = true;
    final offer = await call._link!.offer();
    if (call.isOver) return;
    unawaited(_signal(call, CallSignalKind.renegotiate, content: offer));
  }

  Future<void> _takeCandidate(Call call, CallCandidate candidate) async {
    if (call._takesCandidates) {
      await call._link!.addCandidate(candidate);
    } else {
      call._candidates.add(candidate);
    }
  }

  Future<void> _takeKeptCandidates(Call call) async {
    call._takesCandidates = true;
    for (final candidate in call._candidates) {
      await call._link!.addCandidate(candidate);
    }
    call._candidates.clear();
  }

  void _expectConnection(Call call) {
    call._timer?.cancel();
    if (call.phase == .connected) return;
    call._timer = Timer(delays.connecting, () => _lose(call));
  }

  void _onLinkState(Call call, CallLinkState state) {
    if (call.isOver) return;
    switch (state) {
      case CallLinkState.connected:
        call._timer?.cancel();
        call
          .._phase = .connected
          .._interrupted = false
          .._connectedAt ??= DateTime.now();
        notifyListeners();
      case CallLinkState.interrupted:
        call._interrupted = true;
        notifyListeners();
      case CallLinkState.lost:
        _lose(call);
    }
  }

  void _lose(Call call) {
    if (call.isOver) return;
    if (call._wasSent) unawaited(_signal(call, CallSignalKind.hangup));
    _finish(call, .lost);
  }

  /// Runs [action] after what the link of [call] was already asked. What it
  /// fails at ends the call.
  Future<void> _step(Call call, Future<void> Function() action) =>
      call._steps = call._steps.then((_) async {
        if (call.isOver) return;
        try {
          await action();
        } catch (e, trace) {
          // WebRTC throws strings on some platforms
          debugPrint('A call failed: $e\n$trace');
          _lose(call);
        }
      });

  void _finish(Call call, CallEnd end) {
    if (call.isOver) return;
    call._timer?.cancel();
    call
      .._phase = .ended
      .._end = end;
    _remember(_over, _nameOf(call.me, call.peer, call.id));
    final link = call._link;
    call._link = null;
    if (link != null) unawaited(link.close());
    notifyListeners();
    call._timer = Timer(
      end.isFailure ? delays.failed : delays.ended,
      () => dismiss(call),
    );
  }

  /// Takes a call that ended off the screen.
  void dismiss(Call call) {
    if (!call.isOver || !identical(call, _current)) return;
    call._timer?.cancel();
    _current = null;
    notifyListeners();
  }

  /// Tells the other, or [to], one step of [call], after those before it.
  Future<_Delivery> _signal(
    Call call,
    CallSignalKind kind, {
    String content = '',
    String? to,
  }) {
    final sent = call._signals.then((_) async {
      // the other devices of the user ring until they hear of it
      final outlivesIt =
          kind == CallSignalKind.hangup ||
          kind == CallSignalKind.reject ||
          to == call.me;
      if (call.isOver && !outlivesIt) return _Delivery.lost;
      var delivery = _Delivery.lost;
      await withChat(call.me, (chat) async {
        delivery = await _tell(
          chat,
          to ?? call.peer,
          kind,
          callId: call.id,
          content: content,
          isVideo: call.isVideo,
        );
      });
      return delivery;
    });
    call._signals = sent.then((_) {}, onError: (_) {});
    return sent;
  }

  Future<_Delivery> _tell(
    ChatService chat,
    String recipient,
    CallSignalKind kind, {
    required String callId,
    String content = '',
    bool isVideo = false,
  }) async {
    final relays = recipient == chat.me
        ? chat.identityRelays
        : switch (await chat.dmRelaysFetcher.lookup(recipient)) {
            EventFound(:final event) => dmRelaysOf(event),
            EventNotFound() => const <RelayUrl>[],
            EventUnavailable() => null,
          };
    if (relays == null) return _Delivery.lost;
    if (relays.isEmpty) return _Delivery.nowhere;
    final Nip01Event signed;
    try {
      signed = await chat.uncachedIdentity.sign(
        callEvent(
          kind,
          sender: chat.me,
          recipient: recipient,
          callId: callId,
          content: content,
          isVideo: isVideo,
        ),
      );
    } on SignerRequestException {
      return _Delivery.lost;
    }
    final (:event, :key) = await wrapCallEvent(
      signed,
      recipient: recipient,
      signerFactory: signerFactory,
    );
    // the relays give it back to this device
    _remember(_wraps, event.id);
    final publish = chat.publishes.publish(
      event,
      relays: relays,
      // as the key of the wrap: the relay does not learn who calls
      auth: AuthPolicy.allow(key),
      timeout: delays.delivery,
    );
    unawaited(
      publish.done.then((_) {
        for (final relay in relays) {
          unawaited(
            chat.relayManager.closeConnection(
              RelayConnectionKey.authenticated(relay, key.publicKey),
            ),
          );
        }
      }),
    );
    await for (final outcomes in publish.outcomesStream) {
      if (outcomes.values.any((outcome) => outcome.accepted)) {
        return _Delivery.taken;
      }
    }
    return _deliveryOf(publish.outcomes.values);
  }

  /// A relay that is silent while another refuses is down: it says nothing of
  /// the connection of this device.
  static _Delivery _deliveryOf(Iterable<RelayPublishOutcome> outcomes) {
    if (outcomes.any((outcome) => outcome.accepted)) return _Delivery.taken;
    final answers = outcomes.where(
      (outcome) =>
          outcome.status == RelayPublishStatus.refused ||
          refusesForGood(outcome),
    );
    if (answers.any((answer) => answer.message.startsWith(kUnheard))) {
      return _Delivery.unheard;
    }
    return answers.isNotEmpty && answers.every(refusesForGood)
        ? _Delivery.refused
        : _Delivery.lost;
  }

  /// A version 4 UUID.
  String _newId() {
    final bytes = [for (var i = 0; i < 16; i++) _random.nextInt(256)];
    bytes[6] = bytes[6] & 0x0f | 0x40;
    bytes[8] = bytes[8] & 0x3f | 0x80;
    final hex = [
      for (final byte in bytes) byte.toRadixString(16).padLeft(2, '0'),
    ].join();
    return [
      hex.substring(0, 8),
      hex.substring(8, 12),
      hex.substring(12, 16),
      hex.substring(16, 20),
      hex.substring(20),
    ].join('-');
  }

  static int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  @override
  void dispose() {
    _disposed = true;
    unfollow();
    _current?._timer?.cancel();
    unawaited(_current?._link?.close());
    super.dispose();
  }
}
