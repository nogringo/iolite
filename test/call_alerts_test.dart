import 'package:dostr_core/dostr_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/l10n/app_localizations.dart';
import 'package:iolite/src/calls/call_alerts.dart';
import 'package:iolite/src/calls/call_signals.dart';
import 'package:iolite/src/calls/call_sounds.dart';
import 'package:iolite/src/calls/calls.dart';
import 'package:iolite/src/calls/system_calls.dart';
import 'package:iolite/src/push/message_notifications.dart';
import 'package:iolite/src/push/notification_shelf.dart';
import 'package:material_ui/material_ui.dart' show Locale;

import 'fake_call_link.dart';
import 'fake_calls.dart';

class _Sounds implements CallSounds {
  CallSound? playing;

  @override
  Future<void> play(CallSound? sound) async => playing = sound;
}

class _Shelf implements NotificationShelf {
  final posted = <String, NotificationContent>{};

  List<String> get texts => [
    for (final one in posted.values) '${one.title}: ${one.body}',
  ];

  @override
  Future<void> post(NotificationContent content) async =>
      posted[content.tag] = content;

  @override
  Future<void> cancel(String tag) async => posted.remove(tag);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Android, as the app sees it, or iOS when it [leads].
class _System implements SystemCalls {
  final said = <String>[];
  late Future<void> Function(CallNote note) answer;
  late Future<void> Function(CallNote note) hangUp;
  late void Function(CallNote note, bool isOn) microphone;
  late void Function(CallNote note, bool isOn) speaker;

  @override
  final bool leads;

  _System({this.leads = false});

  /// The call whose notification outlived iolite.
  CallNote? leftRinging;

  @override
  void listen({
    required Future<void> Function(CallNote note) onAnswer,
    required Future<void> Function(CallNote note) onHangUp,
    required Future<bool> Function(CallNote note, Nip01Event? wrap) onRing,
    required void Function(CallNote note, bool isOn) onMicrophone,
    required void Function(CallNote note, bool isOn) onSpeaker,
  }) {
    answer = onAnswer;
    hangUp = onHangUp;
    microphone = onMicrophone;
    speaker = onSpeaker;
  }

  @override
  Future<void> ring(
    CallNote note, {
    required String name,
    required String text,
    required String channelName,
    required Duration lasts,
    String? identity,
  }) async => said.add('ring $name: $text');

  @override
  Future<void> settle(CallNote note) async {
    leftRinging = null;
    said.add('settle');
  }

  @override
  Future<CallNote?> ringing() async => leftRinging;

  @override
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
  }) async => said.add(
    [
      atEar ? 'at ear' : 'away',
      connectedAt == null ? 'waits' : 'talks',
      if (leads && !microphoneOn) 'muted',
      if (leads && ringsBack) 'rings back',
    ].join(', '),
  );

  @override
  Future<void> clear(CallNote note) async => said.add('clear');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late FakeCallChat chat;
  late FakeCallLinks links;
  late Calls calls;
  late CallAlerts alerts;
  late _Sounds sounds;
  late _Shelf shelf;
  late bool isInFront;

  CallNote noteOf(String id) =>
      (id: id, me: chat.me, peer: chat.friend.publicKey, isVideo: false);

  void launch({SystemCalls? system}) {
    chat = FakeCallChat();
    links = FakeCallLinks();
    sounds = _Sounds();
    shelf = _Shelf();
    calls = fakeCallsOf(
      chat,
      links,
      onRing: (chat, call) => alerts.ring(chat, call),
      onGone: (chat, id, {missedFrom}) =>
          alerts.withdraw(chat, id, missedFrom: missedFrom),
    );
    AppLocalizations l10n() => lookupAppLocalizations(const Locale('en'));
    final profiles = NamedAll('Alice');
    final notifications = MessageNotifications(
      profiles: profiles,
      l10n: l10n,
      hasSeveralIdentities: () => false,
      onOpened: (_) {},
      shelf: shelf,
    );
    alerts = CallAlerts(
      calls: calls,
      profiles: profiles,
      l10n: l10n,
      sounds: sounds,
      system: system,
      notifications: () => notifications,
      isInFront: () => isInFront,
      onAnswer: calls.accept,
      onRing: (_, _) async => false,
    );
    addTearDown(calls.dispose);
  }

  setUp(() => isInFront = true);

  test('a call before the eyes of the user only rings', () async {
    launch();
    await tellFrom(chat, calls, CallSignalKind.offer);
    expect(sounds.playing, CallSound.ring);
    expect(shelf.posted, isEmpty);
    await calls.accept(calls.current!);
    expect(sounds.playing, isNull);
  });

  test('elsewhere, a notification tells it, and what was missed', () async {
    launch();
    isInFront = false;
    await tellFrom(
      chat,
      calls,
      CallSignalKind.offer,
      callId: 'one',
      isVideo: true,
    );
    expect(sounds.playing, CallSound.ring);
    expect(shelf.texts, ['Alice: Video call']);
    await tellFrom(chat, calls, CallSignalKind.hangup, callId: 'one');
    await pumpEventQueue();
    expect(sounds.playing, isNull);
    expect(shelf.texts, ['Alice: Missed video call']);
    expect(shelf.posted.values.single.payload, contains('held'));
  });

  test('a call goes by the name the user gave who makes it', () async {
    launch();
    isInFront = false;
    chat.friendName = 'Mum';
    await tellFrom(chat, calls, CallSignalKind.offer, callId: 'one');
    expect(shelf.texts, ['Mum: Voice call']);
    await tellFrom(chat, calls, CallSignalKind.hangup, callId: 'one');
    await pumpEventQueue();
    expect(shelf.texts, ['Mum: Missed call']);
  });

  test('a call that comes while the user leaves is notified then', () async {
    launch();
    await tellFrom(chat, calls, CallSignalKind.offer);
    expect(shelf.posted, isEmpty);
    isInFront = false;
    alerts.update();
    await pumpEventQueue();
    expect(shelf.texts, ['Alice: Voice call']);
    await calls.hangUp(calls.current!);
    await pumpEventQueue();
    expect(shelf.posted, isEmpty, reason: 'declined, not missed');
  });

  test('a muted conversation neither rings nor notifies', () async {
    launch();
    isInFront = false;
    chat.isFriendMuted = true;
    await tellFrom(chat, calls, CallSignalKind.offer, callId: 'one');
    expect(calls.current!.phase, CallPhase.ringing);
    expect(sounds.playing, isNull);
    await tellFrom(chat, calls, CallSignalKind.hangup, callId: 'one');
    await pumpEventQueue();
    expect(shelf.posted, isEmpty);
  });

  test('Android rings, then keeps the call until its end', () async {
    final system = _System();
    launch(system: system);
    isInFront = false;
    await tellFrom(chat, calls, CallSignalKind.offer, callId: 'one');
    expect(system.said, ['ring Alice: Voice call']);
    expect(sounds.playing, isNull);

    // the screen of the call shows over the lock screen
    isInFront = true;
    alerts.update();
    expect(sounds.playing, isNull, reason: 'the notification still rings');

    system.said.clear();
    await system.answer(noteOf('one'));
    expect(calls.current!.phase, CallPhase.connected);
    expect(system.said.first, 'settle');
    expect(system.said.last, 'at ear, talks');

    system.said.clear();
    await calls.setSpeaker(calls.current!, true);
    expect(system.said, ['away, talks']);

    system.said.clear();
    await system.hangUp(noteOf('one'));
    expect(system.said, ['clear']);
    expect(calls.current!.end, CallEnd.hungUp);
  });

  test('CallKit rings in front of iolite too, and iolite never does', () async {
    final system = _System(leads: true);
    launch(system: system);
    await tellFrom(chat, calls, CallSignalKind.offer, callId: 'one');
    await pumpEventQueue();
    expect(system.said, ['ring Alice: Voice call']);
    expect(sounds.playing, isNull);

    system.said.clear();
    await calls.accept(calls.current!);
    expect(system.said.first, 'at ear, waits', reason: 'to have the sound');
    expect(system.said.last, 'at ear, talks');

    system.said.clear();
    system.microphone(noteOf('one'), false);
    expect(links.last.microphone, isFalse);
    system.speaker(noteOf('one'), true);
    expect(calls.current!.speakerOn, isTrue);
    expect(system.said, ['at ear, talks, muted', 'away, talks, muted']);
    system.microphone(noteOf('other'), true);
    expect(calls.current!.microphoneOn, isFalse);

    system.said.clear();
    await tellFrom(chat, calls, CallSignalKind.hangup, callId: 'one');
    expect(system.said, everyElement('clear'));
    expect(system.said, isNotEmpty);
  });

  test('CallKit is told that a call it rings for is over', () async {
    final system = _System(leads: true);
    launch(system: system);
    await tellFrom(chat, calls, CallSignalKind.offer, callId: 'one');
    // before iolite knows the name, and so before it asks to ring
    await calls.hangUp(calls.current!);
    expect(system.said, contains('clear'));
  });

  test('an answer given before iolite knows of the call is kept', () async {
    final system = _System();
    launch(system: system);
    await system.answer(noteOf('one'));
    await tellFrom(chat, calls, CallSignalKind.offer, callId: 'one');
    await pumpEventQueue();
    expect(calls.current!.phase, CallPhase.connected);
  });

  test('so is a refusal', () async {
    final system = _System();
    launch(system: system);
    isInFront = false;
    await system.hangUp(noteOf('one'));
    await tellFrom(chat, calls, CallSignalKind.offer, callId: 'one');
    await pumpEventQueue();
    expect(calls.current, isNull);
    expect(system.said, isEmpty);
  });

  test('a notification that outlived iolite goes with its call', () async {
    final system = _System();
    launch(system: system);
    system.leftRinging = noteOf('one');
    isInFront = false;
    await tellFrom(chat, calls, CallSignalKind.hangup, callId: 'other');
    expect(system.leftRinging, isNotNull);
    expect(shelf.posted, isEmpty);
    await tellFrom(chat, calls, CallSignalKind.hangup, callId: 'one');
    await pumpEventQueue();
    expect(system.leftRinging, isNull);
    expect(shelf.texts, ['Alice: Missed call']);
  });
}
