import 'dart:async';
import 'dart:convert';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/calls/call_relays.dart';
import 'package:iolite/src/calls/call_signals.dart';
import 'package:iolite/src/calls/calls.dart';
import 'package:iolite/src/chat/chat_service.dart';

import 'chat_devices.dart';
import 'fake_call_link.dart';

const _signers = Bip340SignerFactory();
final _verifier = Bip340EventVerifier();

/// One device that can call.
class Phone {
  final ChatService chat;
  final Calls calls;
  final FakeCallLinks links;

  /// Whether its relays refuse the answers to its calls, as they are found to.
  Future<bool> hasNoWayBack = Future.value(false);
  final List<String> rang;

  Phone(this.chat, this.calls, this.links, this.rang);

  Call? get call => calls.current;
  CallPhase? get phase => call?.phase;
  CallEnd? get end => call?.end;
}

final _phones = <Phone>[];

Future<Phone> phoneOf(
  NostrSigner identity, {
  Set<String> follows = const {},
  CallDelays delays = const CallDelays(ended: Duration(minutes: 1)),
}) async {
  if (follows.isNotEmpty) {
    relay.publish(
      await identity.sign(
        Nip01Event(
          pubkey: identity.publicKey,
          kind: kFollowListKind,
          tags: [
            for (final pubkey in follows) ['p', pubkey],
          ],
          content: '',
        ),
      ),
    );
  }
  final isAlice = identity.publicKey == alice.publicKey;
  final chat = (await open(
    identity: identity,
    dataKeys: [isAlice ? aliceData : bobData],
  )).chat;
  final links = FakeCallLinks();
  final rang = <String>[];
  late final Phone phone;
  final calls = Calls(
    withChat: (pubkey, action) async {
      if (pubkey != chat.me) return false;
      await action(chat);
      return true;
    },
    openLink: links.open,
    findRelays: (_) => links.findRelays(),
    hasNoWayBack: (_) => phone.hasNoWayBack,
    hidesAddress: () => links.hidesAddress,
    signerFactory: _signers,
    verifier: _verifier,
    onRing: (_, call) async => rang.add(call.id),
    delays: delays,
  )..follow(chat);
  phone = Phone(chat, calls, links, rang);
  _phones.add(phone);
  await until(
    () =>
        chat.identityRelays.isNotEmpty &&
        chat.known.containsAll(follows) &&
        relay
            .received('REQ')
            .where((req) => jsonEncode(req).contains('$kCallWrapKind'))
            .where((req) => jsonEncode(req).contains(chat.me))
            .isNotEmpty,
  );
  return phone;
}

/// What reached the relay for the holder of [signer], opened.
Future<List<CallSignal>> signalsTo(NostrSigner signer) async => [
  for (final message in relay.received('EVENT'))
    if (Nip01Event.fromJson(message[1] as Map<String, dynamic>) case final wrap
        when wrap.kind == kCallWrapKind &&
            wrap.tags.any((tag) => tag[1] == signer.publicKey))
      (await openCallWrap(wrap, signer: signer, verifier: _verifier))!,
];

/// Sends [kind] to [to] as another app would. Returns the wrap.
Future<Nip01Event> send(
  NostrSigner from,
  String to,
  CallSignalKind kind, {
  String callId = 'call',
  String content = '',
  Duration age = Duration.zero,
  List<List<String>> moreTags = const [],
}) async {
  final event = callEvent(
    kind,
    sender: from.publicKey,
    recipient: to,
    callId: callId,
    content: content,
  );
  final signed = await from.sign(
    Nip01Event(
      pubkey: event.pubkey,
      kind: event.kind,
      tags: [...event.tags, ...moreTags],
      content: event.content,
      createdAt: event.createdAt - age.inSeconds,
    ),
  );
  final (event: wrap, key: _) = await wrapCallEvent(
    signed,
    recipient: to,
    signerFactory: _signers,
  );
  relay.publish(wrap);
  return wrap;
}

Future<void> settle() => Future.delayed(const Duration(milliseconds: 400));

Future<void> main() async {
  useChatDevices();

  tearDown(() {
    for (final phone in _phones) {
      phone.calls.dispose();
    }
    _phones.clear();
  });

  Future<(Phone, Phone)> friends({
    CallDelays delays = const CallDelays(ended: Duration(minutes: 1)),
  }) async => (
    await phoneOf(alice, follows: {bob.publicKey}, delays: delays),
    await phoneOf(bob, follows: {alice.publicKey}, delays: delays),
  );

  test('two people call each other, then hang up', () async {
    final (a, b) = await friends();
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    expect(a.phase, CallPhase.offering);
    expect(a.call!.isDelivered, isTrue);
    await until(() => b.phase == CallPhase.ringing);
    expect(b.call!.peer, alice.publicKey);
    expect(b.call!.isVideo, isFalse);
    expect(b.links.opened, isEmpty, reason: 'the microphone waits');
    expect(b.rang, [a.call!.id]);

    await b.calls.accept(b.call!);
    await until(() => a.phase == CallPhase.connected);
    expect(b.phase, CallPhase.connected);
    expect(a.call!.remoteView, isNull);

    await a.calls.hangUp(a.call!);
    await until(() => b.phase == CallPhase.ended);
    expect((a.end, b.end), (CallEnd.hungUp, CallEnd.hungUp));
    expect(a.links.last.isClosed && b.links.last.isClosed, isTrue);
  });

  test('the relay sees neither who calls nor what for', () async {
    final (a, b) = await friends();
    await a.calls.start(a.chat, bob.publicKey, isVideo: true);
    await until(() => b.phase == CallPhase.ringing);
    await b.calls.accept(b.call!);
    await until(() => a.phase == CallPhase.connected);
    await until(() async => (await signalsTo(bob)).length == 2);

    final wraps = [
      for (final message in relay.received('EVENT'))
        Nip01Event.fromJson(message[1] as Map<String, dynamic>),
    ].where((event) => event.kind == kCallWrapKind).toList();
    expect(wraps.map((wrap) => wrap.pubkey).toSet(), hasLength(wraps.length));
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    for (final wrap in wraps) {
      expect(wrap.pubkey, isNot(anyOf(alice.publicKey, bob.publicKey)));
      expect(wrap.tags, hasLength(1));
      expect(wrap.createdAt, closeTo(now, 10));
    }
    final [offer, own] = await signalsTo(bob);
    expect(offer.kind, CallSignalKind.offer);
    expect(offer.isVideo, isTrue);
    // for the other devices of the one who answers
    expect((own.kind, own.sender), (CallSignalKind.answer, bob.publicKey));
  });

  test('a stranger does not ring, and gets no answer', () async {
    final a = await phoneOf(alice);
    final b = await phoneOf(bob, follows: {alice.publicKey});
    await b.calls.start(b.chat, alice.publicKey, isVideo: false);
    await settle();
    expect(a.call, isNull);
    expect(a.rang, isEmpty);
    expect(await signalsTo(bob), isEmpty);
    expect(b.phase, CallPhase.offering);
  });

  test('a blocked account does not ring', () async {
    final (a, b) = await friends();
    a.chat.setBlocked(bob.publicKey, true);
    await b.calls.start(b.chat, alice.publicKey, isVideo: false);
    await settle();
    expect(a.call, isNull);
  });

  test('a call can be declined, or given up', () async {
    final (a, b) = await friends();
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    await until(() => b.phase == CallPhase.ringing);
    await b.calls.hangUp(b.call!);
    await until(() => a.phase == CallPhase.ended);
    expect((a.end, b.end), (CallEnd.declined, CallEnd.declined));

    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    await until(() => b.phase == CallPhase.ringing);
    await a.calls.hangUp(a.call!);
    await until(() => b.phase == CallPhase.ended);
    expect(b.end, CallEnd.missed);
  });

  test('a second call finds the line busy', () async {
    final (a, b) = await friends();
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    await until(() => b.phase == CallPhase.ringing);
    final first = b.call;
    await send(alice, bob.publicKey, CallSignalKind.offer, callId: 'second');
    await until(
      () async => (await signalsTo(alice)).any(
        (signal) =>
            signal.kind == CallSignalKind.reject &&
            signal.callId == 'second' &&
            signal.content == kBusy,
      ),
    );
    expect(b.call, same(first));
    expect(b.phase, CallPhase.ringing);

    await send(
      bob,
      alice.publicKey,
      CallSignalKind.reject,
      callId: a.call!.id,
      content: kBusy,
    );
    await until(() => a.phase == CallPhase.ended);
    expect(a.end, CallEnd.busy);
  });

  test('a call nobody answers ends on both sides', () async {
    final (a, b) = await friends(
      delays: const CallDelays(
        ringing: Duration(seconds: 1),
        ended: Duration(minutes: 1),
      ),
    );
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    await until(() => a.phase == CallPhase.ended);
    await until(() => b.phase == CallPhase.ended);
    expect((a.end, b.end), (CallEnd.noAnswer, CallEnd.missed));
  });

  test('a call that finds no way ends', () async {
    final (a, b) = await friends(
      delays: const CallDelays(
        connecting: Duration(seconds: 1),
        ended: Duration(minutes: 1),
      ),
    );
    a.links.connects = b.links.connects = false;
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    await until(() => b.phase == CallPhase.ringing);
    await b.calls.accept(b.call!);
    await until(() => a.phase == CallPhase.connecting);
    await until(() => a.phase == CallPhase.ended && b.phase == CallPhase.ended);
    expect({a.end, b.end}, contains(CallEnd.lost));
  });

  test('the other devices stop ringing once one answers', () async {
    final (a, b) = await friends();
    final tablet = await phoneOf(bob);
    await until(() => tablet.chat.known.contains(alice.publicKey));
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    await until(
      () => b.phase == CallPhase.ringing && tablet.phase == CallPhase.ringing,
    );
    await b.calls.accept(b.call!);
    await until(() => tablet.phase == CallPhase.ended);
    expect(tablet.end, CallEnd.answeredElsewhere);
    await until(() => a.phase == CallPhase.connected);
    expect(b.phase, CallPhase.connected);

    await a.calls.hangUp(a.call!);
    await until(() => b.phase == CallPhase.ended);
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    await until(
      () => b.phase == CallPhase.ringing && tablet.phase == CallPhase.ringing,
    );
    await tablet.calls.hangUp(tablet.call!);
    await until(() => b.phase == CallPhase.ended);
    expect(b.end, CallEnd.declinedElsewhere);
  });

  test('the candidates wait for the link', () async {
    final (a, b) = await friends();
    String candidate(String name) => CallCandidate(name, '0', 0).toContent();
    // before its offer
    await send(
      alice,
      bob.publicKey,
      CallSignalKind.candidate,
      content: candidate('early'),
    );
    await settle();
    await send(
      alice,
      bob.publicKey,
      CallSignalKind.offer,
      content: 'v=0\r\nm=audio 9 X 1\r\n',
    );
    await until(() => b.phase == CallPhase.ringing);
    await send(
      alice,
      bob.publicKey,
      CallSignalKind.candidate,
      content: candidate('ringing'),
    );
    await settle();
    await b.calls.accept(b.call!);
    expect(b.links.last.candidates, ['early', 'ringing']);
    await send(
      alice,
      bob.publicKey,
      CallSignalKind.candidate,
      content: candidate('late'),
    );
    await until(() => b.links.last.candidates.length == 3);

    b.links.last.onCandidate(const CallCandidate('mine', '0', 0));
    await until(
      () async => (await signalsTo(alice)).any(
        (signal) =>
            signal.kind == CallSignalKind.candidate &&
            CallCandidate.tryParse(signal.content)!.candidate == 'mine',
      ),
    );
    expect(a.call, isNull);
  });

  test('a voice call becomes a video call', () async {
    final (a, b) = await friends();
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    await until(() => b.phase == CallPhase.ringing);
    await b.calls.accept(b.call!);
    await until(() => a.phase == CallPhase.connected);

    await a.calls.setCamera(a.call!, true);
    await until(() => b.call!.peerSendsVideo);
    expect(b.call!.remoteView, isNotNull);
    expect(b.call!.cameraOn, isFalse);
    await until(() => a.links.last.remote.length == 2);

    await a.calls.setCamera(a.call!, false);
    await until(() => !b.call!.peerSendsVideo);
    expect(a.phase, CallPhase.connected);
  });

  test('two cameras turned on at once end up both on', () async {
    final (a, b) = await friends();
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    await until(() => b.phase == CallPhase.ringing);
    await b.calls.accept(b.call!);
    await until(() => a.phase == CallPhase.connected);

    await Future.wait([
      a.calls.setCamera(a.call!, true),
      b.calls.setCamera(b.call!, true),
    ]);
    await until(() => a.call!.peerSendsVideo && b.call!.peerSendsVideo);
    final [higher, lower] = a.chat.me.compareTo(b.chat.me) > 0
        ? [a, b]
        : [b, a];
    expect(higher.links.last.rolledBack, 0);
    expect(lower.links.last.rolledBack, lessThanOrEqualTo(1));
    expect((a.phase, b.phase), (CallPhase.connected, CallPhase.connected));
  });

  test('a camera that is refused leaves the call as it was', () async {
    final (a, b) = await friends();
    a.links.cameraWorks = false;
    await a.calls.start(a.chat, bob.publicKey, isVideo: true);
    expect(a.call!.cameraRefused, isTrue);
    await until(() => b.phase == CallPhase.ringing);
    await b.calls.accept(b.call!);
    await until(() => a.phase == CallPhase.connected);
    expect(a.call!.peerSendsVideo, isTrue);
    expect(b.call!.peerSendsVideo, isFalse);
    await a.calls.setCamera(a.call!, true);
    expect(a.call!.cameraRefused, isTrue);
    expect(a.links.last.described, 1, reason: 'nothing to tell the other');
  });

  test('a call needs a microphone', () async {
    final (a, b) = await friends();
    a.links.microphoneWorks = false;
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    expect(a.end, CallEnd.noMicrophone);
    expect(await signalsTo(bob), isEmpty);

    a.links.microphoneWorks = true;
    b.links.microphoneWorks = false;
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    await until(() => b.phase == CallPhase.ringing);
    await b.calls.accept(b.call!);
    expect(b.end, CallEnd.noMicrophone);
    await until(() => a.phase == CallPhase.ended);
    expect(a.end, CallEnd.declined);
  });

  test('a call that would go around the VPN is not made', () async {
    final (a, _) = await friends();
    a.links.isExposed = true;
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    expect(a.end, CallEnd.exposed);
    expect(await signalsTo(bob), isEmpty);
  });

  test('a call goes through the servers found for it', () async {
    final (a, _) = await friends();
    const relays = [
      {
        'urls': ['turn:a.example'],
      },
    ];
    a.links.findRelays = () async => relays;
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    expect(a.phase, CallPhase.offering);
    expect(a.links.relays, relays);
  });

  test('a call does not wait for them for long', () async {
    final (a, b) = await friends(
      delays: const CallDelays(
        ended: Duration(minutes: 1),
        relays: Duration(milliseconds: 50),
      ),
    );
    a.links.findRelays = () => Completer<List<CallRelay>>().future;
    b.links.findRelays = () async => throw const FormatException();
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    await until(() => b.phase == CallPhase.ringing);
    await b.calls.accept(b.call!);
    await until(() => a.phase == CallPhase.connected);
    expect(a.links.relays, isEmpty);
    expect(b.links.relays, isEmpty);
  });

  test('without a server, a hidden address makes no call', () async {
    final (a, _) = await friends();
    a.links.hidesAddress = true;
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    expect(a.end, CallEnd.noRelay);
    expect(await signalsTo(bob), isEmpty);
  });

  test('what is old starts no call, and still ends one', () async {
    final b = await phoneOf(bob, follows: {alice.publicKey});
    const late = Duration(seconds: 25);
    await send(alice, bob.publicKey, CallSignalKind.offer, age: late);
    await settle();
    expect(b.call, isNull);

    // an end that came before its offer
    await send(alice, bob.publicKey, CallSignalKind.hangup, callId: 'gone');
    await settle();
    await send(alice, bob.publicKey, CallSignalKind.offer, callId: 'gone');
    await settle();
    expect(b.call, isNull);

    await send(alice, bob.publicKey, CallSignalKind.offer, callId: 'fresh');
    await until(() => b.phase == CallPhase.ringing);
    await send(
      alice,
      bob.publicKey,
      CallSignalKind.hangup,
      callId: 'fresh',
      age: late,
    );
    await until(() => b.phase == CallPhase.ended);
    expect(b.end, CallEnd.missed);
  });

  test('an old call is taken when the user already answered it', () async {
    final b = await phoneOf(bob, follows: {alice.publicKey});
    const late = Duration(seconds: 25);
    int asked() => relay
        .received('REQ')
        .where((req) => jsonEncode(req).contains('$kCallWrapKind'))
        .length;
    final wrap = await send(
      alice,
      bob.publicKey,
      CallSignalKind.offer,
      age: late,
    );
    await settle();
    expect(b.call, isNull);

    final before = asked();
    b.calls.expect('call');
    await until(() => asked() > before);
    // the mock relay keeps no ephemeral event
    await b.calls.receive(b.chat, wrap);
    expect(b.phase, CallPhase.ringing);
  });

  group('a call the system already rings for', () {
    const late = Duration(seconds: 25);

    test('is taken however old, and followed', () async {
      final b = await phoneOf(bob, follows: {alice.publicKey});
      b.calls.unfollow();
      final wrap = await send(
        alice,
        bob.publicKey,
        CallSignalKind.offer,
        age: late,
      );
      expect(await b.calls.take(b.chat, 'call', wrap), isTrue);
      expect(b.phase, CallPhase.ringing);
      expect(b.rang, ['call']);
      expect(await b.calls.take(b.chat, 'call', wrap), isTrue);
      expect(b.rang, ['call'], reason: 'once');

      var isSettled = false;
      unawaited(b.calls.settled('call').then((_) => isSettled = true));
      await settle();
      expect(isSettled, isFalse);
      await send(alice, bob.publicKey, CallSignalKind.hangup);
      await until(() => isSettled);
      expect(b.end, CallEnd.missed);
      expect(await b.calls.take(b.chat, 'call', wrap), isFalse);
    });

    test('comes from the relays without its offer', () async {
      final b = await phoneOf(bob, follows: {alice.publicKey});
      final taken = b.calls.take(b.chat, 'call', null);
      await settle();
      await send(alice, bob.publicKey, CallSignalKind.offer, age: late);
      expect(await taken, isTrue);
      expect(b.phase, CallPhase.ringing);
    });

    test('does not ring once it is settled', () async {
      final b = await phoneOf(
        bob,
        follows: {alice.publicKey},
        delays: const CallDelays(arrival: Duration(milliseconds: 200)),
      );
      expect(await b.calls.take(b.chat, 'nowhere', null), isFalse);

      final given = b.calls.take(b.chat, 'call', null);
      await settle();
      expect(await given, isFalse);

      await b.calls.refuse(bob.publicKey, alice.publicKey, 'call');
      final wrap = await send(alice, bob.publicKey, CallSignalKind.offer);
      expect(await b.calls.take(b.chat, 'call', wrap), isFalse);
      expect(b.rang, isEmpty);
    });

    test('waits for another to end', () async {
      final b = await phoneOf(bob, follows: {alice.publicKey});
      await send(alice, bob.publicKey, CallSignalKind.offer, callId: 'first');
      await until(() => b.phase == CallPhase.ringing);
      final wrap = await send(alice, bob.publicKey, CallSignalKind.offer);
      expect(await b.calls.take(b.chat, 'call', wrap), isFalse);
      expect(b.call!.id, 'first');
    });
  });

  test('a call can be declined without its offer', () async {
    final (a, b) = await friends();
    await a.calls.start(a.chat, bob.publicKey, isVideo: false);
    await until(() => a.phase == CallPhase.offering && a.call!.isDelivered);
    b.calls.unfollow();
    await b.calls.refuse(bob.publicKey, alice.publicKey, a.call!.id);
    await until(() => a.phase == CallPhase.ended);
    expect(a.end, CallEnd.declined);
  });

  test('what another device settled first does not ring', () async {
    final b = await phoneOf(bob, follows: {alice.publicKey});
    await send(bob, bob.publicKey, CallSignalKind.reject);
    await settle();
    await send(alice, bob.publicKey, CallSignalKind.offer);
    await settle();
    expect(b.call, isNull);
  });

  test('only the other ends a call, and by its id', () async {
    final b = await phoneOf(bob, follows: {alice.publicKey});
    final mallory = _signers.createWithNewKeyPair();
    await send(alice, bob.publicKey, CallSignalKind.offer);
    await until(() => b.phase == CallPhase.ringing);
    await send(mallory, bob.publicKey, CallSignalKind.hangup);
    await send(alice, bob.publicKey, CallSignalKind.hangup, callId: 'other');
    await settle();
    expect(b.phase, CallPhase.ringing);
  });

  test('a group call does not ring', () async {
    final b = await phoneOf(bob, follows: {alice.publicKey});
    await send(
      alice,
      bob.publicKey,
      CallSignalKind.offer,
      moreTags: [
        ['p', _signers.createWithNewKeyPair().publicKey],
      ],
    );
    await settle();
    expect(b.call, isNull);
  });

  group('says when the other cannot be reached:', () {
    /// How a call to bob ends when the relay answers [reason].
    Future<CallEnd?> endWhen(Phone a, String reason) async {
      relay.rejectEventsWith = reason;
      await a.calls.start(a.chat, bob.publicKey, isVideo: false);
      return a.end;
    }

    test('they say nowhere where they receive messages', () async {
      final a = await phoneOf(alice, follows: {bob.publicKey});
      final nobody = _signers.createWithNewKeyPair().publicKey;
      await a.calls.start(a.chat, nobody, isVideo: false);
      expect(a.end, CallEnd.unreachable);
    });

    test('their relay takes no calls', () async {
      final a = await phoneOf(alice, follows: {bob.publicKey});
      expect(await endWhen(a, 'blocked: no calls here'), CallEnd.takesNoCalls);
      expect(await endWhen(a, 'pow: 16 bits'), CallEnd.takesNoCalls);
    });

    test('nobody listens on their relay', () async {
      final a = await phoneOf(alice, follows: {bob.publicKey});
      expect(await endWhen(a, 'mute: nobody listens'), CallEnd.noAnswer);
    });

    test('their relay may take the call later', () async {
      final a = await phoneOf(alice, follows: {bob.publicKey});
      expect(await endWhen(a, 'rate-limited: slow'), CallEnd.notDelivered);
      expect(await endWhen(a, 'error: full'), CallEnd.notDelivered);
    });

    test('one of their relays is gone', () async {
      final gone = MockRelay();
      await gone.start();
      relay.publish(
        await bob.sign(
          Nip01Event(
            pubkey: bob.publicKey,
            kind: 10050,
            tags: [
              ['relay', relay.url],
              ['relay', gone.url],
            ],
            content: '',
            createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 1,
          ),
        ),
      );
      await gone.stop();
      final a = await phoneOf(alice, follows: {bob.publicKey});
      expect(await endWhen(a, 'blocked: no calls here'), CallEnd.takesNoCalls);
      expect(await endWhen(a, 'mute: nobody listens'), CallEnd.noAnswer);
    });

    test('no relay answers', () async {
      final a = await phoneOf(
        alice,
        follows: {bob.publicKey},
        delays: const CallDelays(
          delivery: Duration(seconds: 1),
          ended: Duration(minutes: 1),
        ),
      );
      await a.chat.dmRelaysFetcher.lookup(bob.publicKey);
      relay.onMessage = (_, message) => message.first == 'EVENT';
      await a.calls.start(a.chat, bob.publicKey, isVideo: false);
      expect(a.end, CallEnd.notDelivered);
    });
  });

  group('a caller whose relays take no calls', () {
    /// Has the relay refuse the steps of a call to [signer].
    void refuseCallsTo(NostrSigner signer) =>
        relay.onMessage = (client, message) {
          if (message
              case [
                'EVENT',
                {
                  'kind': kCallWrapKind,
                  'id': final id,
                  'tags': [[_, final to]],
                },
              ]
              when to == signer.publicKey) {
            client.send(['OK', id, false, 'blocked: no calls here']);
            return true;
          }
          return false;
        };

    test('cannot be answered, which the other learns at once', () async {
      final (a, b) = await friends();
      final tablet = await phoneOf(bob);
      await until(() => tablet.chat.known.contains(alice.publicKey));
      b.links.connects = false;
      refuseCallsTo(alice);
      await a.calls.start(a.chat, bob.publicKey, isVideo: false);
      await until(
        () => b.phase == CallPhase.ringing && tablet.phase == CallPhase.ringing,
      );
      await b.calls.accept(b.call!);
      await until(() => b.phase == CallPhase.ended);
      expect(b.end, CallEnd.answerRefused);
      expect(b.links.last.isClosed, isTrue);
      await until(() => tablet.phase == CallPhase.ended);
      expect(tablet.end, CallEnd.answeredElsewhere);
    });

    test('does not call once it is known', () async {
      final (a, b) = await friends();
      a.hasNoWayBack = Future.value(true);
      await a.calls.start(a.chat, bob.publicKey, isVideo: false);
      expect(a.end, CallEnd.noWayBack);
      await settle();
      expect(await signalsTo(bob), isEmpty);
      expect(b.call, isNull);
    });

    test('gives up the call when it is found out later', () async {
      final (a, b) = await friends();
      final found = Completer<bool>();
      a.hasNoWayBack = found.future;
      await a.calls.start(a.chat, bob.publicKey, isVideo: false);
      await until(() => b.phase == CallPhase.ringing);
      expect(a.phase, CallPhase.offering);
      found.complete(true);
      await until(() => b.phase == CallPhase.ended);
      expect((a.end, b.end), (CallEnd.noWayBack, CallEnd.missed));
    });

    test('keeps the call that was answered all the same', () async {
      final (a, b) = await friends();
      final found = Completer<bool>();
      a.hasNoWayBack = found.future;
      await a.calls.start(a.chat, bob.publicKey, isVideo: false);
      await until(() => b.phase == CallPhase.ringing);
      await b.calls.accept(b.call!);
      await until(() => a.phase == CallPhase.connected);
      found.complete(true);
      await settle();
      expect((a.phase, b.phase), (CallPhase.connected, CallPhase.connected));
    });
  });

  test('an event of a call is the one of NIP-AC', () {
    final offer = callEvent(
      CallSignalKind.offer,
      sender: alice.publicKey,
      recipient: bob.publicKey,
      callId: 'id',
      content: 'sdp',
      isVideo: true,
    );
    expect(offer.kind, 25050);
    expect(offer.content, 'sdp');
    expect(offer.tags, [
      ['p', bob.publicKey],
      ['call-id', 'id'],
      ['call-type', 'video'],
      ['alt', 'WebRTC call offer'],
    ]);
    final answer = callEvent(
      CallSignalKind.answer,
      sender: bob.publicKey,
      recipient: alice.publicKey,
      callId: 'id',
      isVideo: true,
    );
    expect(answer.kind, 25051);
    expect(answer.tags.map((tag) => tag.first), ['p', 'call-id', 'alt']);

    const odd = CallCandidate('a "b" \\ c', null, 2);
    final read = CallCandidate.tryParse(odd.toContent())!;
    expect(
      (read.candidate, read.sdpMid, read.sdpMLineIndex),
      (odd.candidate, null, 2),
    );
    expect(CallCandidate.tryParse('nothing'), isNull);
  });

  test('a session description tells whether a picture comes', () {
    const audio = 'v=0\r\nm=audio 9 X 111\r\na=sendrecv\r\n';
    expect(sendsVideo(audio), isFalse);
    expect(sendsVideo('${audio}m=video 9 X 96\r\na=sendrecv\r\n'), isTrue);
    expect(sendsVideo('${audio}m=video 9 X 96\r\na=sendonly\r\n'), isTrue);
    expect(sendsVideo('${audio}m=video 9 X 96\r\na=recvonly\r\n'), isFalse);
    expect(sendsVideo('${audio}m=video 9 X 96\r\na=inactive\r\n'), isFalse);
    expect(sendsVideo('${audio}m=video 0 X 96\r\na=sendrecv\r\n'), isFalse);
  });
}
