import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/calls/system_calls.dart';

const _channel = MethodChannel('iolite/calls');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const note = (id: 'one', me: 'me', peer: 'alice', isVideo: true);
  // as CallNote in apple/Sources/IoliteShared/Calls.swift writes it
  const written = '["one","me","alice",true]';

  late List<MethodCall> asked;
  late List<Object> heard;

  setUp(() {
    asked = [];
    heard = [];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      asked.add(call);
      return call.method == 'mayRing' ? true : null;
    });
  });

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  /// What the system tells iolite, and what iolite answers.
  Future<Object?> say(String method, Object? arguments) async {
    ByteData? answer;
    await messenger.handlePlatformMessage(
      _channel.name,
      _channel.codec.encodeMethodCall(MethodCall(method, arguments)),
      (data) => answer = data,
    );
    return _channel.codec.decodeEnvelope(answer!);
  }

  SystemCalls listening() => SystemCalls()
    ..listen(
      onAnswer: (note) async => heard.add(('answer', note)),
      onHangUp: (note) async => heard.add(('hangUp', note)),
      onRing: (note, wrap) async {
        heard.add(('ring', note, wrap?.id));
        return wrap != null;
      },
      onMicrophone: (note, isOn) => heard.add(('microphone', note, isOn)),
      onSpeaker: (note, isOn) => heard.add(('speaker', note, isOn)),
    );

  test('hears what the user does in CallKit', () async {
    listening();
    final wrap = Nip01Event(
      pubkey: 'a' * 64,
      kind: 21059,
      tags: const [],
      content: '',
      createdAt: 1,
    );
    expect(
      await say('ring', {'note': written, 'wrap': jsonEncode(wrap.toJson())}),
      isTrue,
    );
    expect(await say('ring', {'note': written}), isFalse);
    await say('answer', {'note': written});
    await say('microphone', {'note': written, 'isOn': false});
    await say('speaker', {'note': written, 'isOn': true});
    // Android
    await say('hangUp', written);
    expect(heard, [
      ('ring', note, wrap.id),
      ('ring', note, null),
      ('answer', note),
      ('microphone', note, false),
      ('speaker', note, true),
      ('hangUp', note),
    ]);
  });

  test('iOS is told when iolite listens, and asked for the keys', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final calls = listening();
    expect(await calls.mayRing(), isTrue);
    await calls.open();
    await calls.clear(note);
    expect(asked.map((call) => call.method), ['mayRing', 'listen', 'clear']);
    expect((asked.last.arguments as Map)['note'], written);
  });

  test('Android needs neither', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final calls = listening();
    expect(await calls.mayRing(), isTrue);
    await calls.open();
    expect(asked, isEmpty);
  });
}
