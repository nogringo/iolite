import 'dart:async';
import 'dart:convert';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/calls/call_relays.dart';
import 'package:iolite/src/calls/hidden_address.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

class _Chat extends ChangeNotifier implements ChatService {
  final NostrSigner _me = const Bip340SignerFactory().createWithNewKeyPair();

  @override
  final List<RelayUrl> identityRelays;

  _Chat(List<String> relays)
    : identityRelays = [for (final relay in relays) RelayUrl.parse(relay)];

  @override
  NostrSigner get uncachedIdentity => _me;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _servers = {
  'iceServers': [
    {
      'urls': [
        'turn:turn.example:3478?transport=udp',
        'turn:turn.example:3478?transport=tcp',
      ],
      'username': 'name',
      'credential': 'word',
    },
  ],
  'ttl': 600,
};

void main() {
  /// What each address answers. The others hang.
  late Map<String, Object> answers;
  late List<http.Request> asked;
  late DateTime now;
  late CallRelays relays;

  setUp(() {
    answers = {
      'https://plain.example': {'name': 'a relay'},
      'https://turn.example': {'turn': 'https://turn.example/turn'},
      'https://turn.example/turn': _servers,
    };
    asked = [];
    now = DateTime.utc(2026, 12, 23, 12);
    relays = CallRelays(
      MockClient((request) {
        asked.add(request);
        final answer = answers['${request.url}'];
        return switch (answer) {
          null => Completer<http.Response>().future,
          final int status => Future.value(http.Response('', status)),
          _ => Future.value(http.Response(jsonEncode(answer), 200)),
        };
      }),
      timeout: const Duration(milliseconds: 200),
      now: () => now,
    );
  });

  test('finds the server of a message relay, and signs for it', () async {
    final chat = _Chat(['wss://plain.example', 'wss://turn.example']);
    expect(await relays.of(chat), [
      for (final transport in ['udp', 'tcp'])
        {
          'urls': ['turn:turn.example:3478?transport=$transport'],
          'username': 'name',
          'credential': 'word',
        },
    ]);

    final header = asked.last.headers['Authorization']!;
    expect(header, startsWith('Nostr '));
    final proof = Nip01Event.fromJson(
      jsonDecode(utf8.decode(base64.decode(header.substring(6))))
          as Map<String, dynamic>,
    );
    expect(proof.kind, 27235);
    expect(proof.pubkey, chat._me.publicKey);
    expect(proof.tags, [
      ['u', 'https://turn.example/turn'],
      ['method', 'GET'],
    ]);
    expect(await Bip340EventVerifier().verify(proof), isTrue);
  });

  test('a relay that is down holds nothing up', () async {
    final chat = _Chat(['wss://down.example', 'wss://turn.example']);
    final watch = Stopwatch()..start();
    expect(await relays.of(chat), hasLength(2));
    expect(watch.elapsed, lessThan(relays.timeout));
    expect(await relays.isOffered(chat), isTrue);
  });

  test('asks again shortly before the end of what it has', () async {
    final chat = _Chat(['wss://turn.example']);
    int signatures() =>
        asked.where((r) => r.headers.containsKey('Authorization')).length;
    await relays.of(chat);
    now = now.add(const Duration(minutes: 8));
    await relays.of(chat);
    expect(signatures(), 1);
    now = now.add(const Duration(minutes: 1));
    await relays.of(chat);
    expect(signatures(), 2);
    await relays.of(_Chat(['wss://turn.example']));
    expect(signatures(), 3, reason: 'someone else');
  });

  test('goes on to the next one when a server refuses', () async {
    answers['https://other.example'] = {'turn': 'https://other.example/turn'};
    answers['https://other.example/turn'] = 429;
    final chat = _Chat(['wss://other.example', 'wss://turn.example']);
    expect(await relays.of(chat), hasLength(2));
  });

  test('tells whether calls are carried, once it knows', () async {
    expect(await relays.isOffered(_Chat(['wss://turn.example'])), isTrue);
    expect(await relays.isOffered(_Chat(['wss://plain.example'])), isFalse);
    expect(await relays.isOffered(_Chat([])), isNull);
    final chat = _Chat(['wss://plain.example', 'wss://down.example']);
    expect(await relays.isOffered(chat), isNull);
    answers['https://down.example'] = {'name': 'up again'};
    expect(await relays.isOffered(chat), isFalse);
  });

  test('takes nothing that WebRTC or privacy would not', () async {
    answers['https://turn.example'] = {'turn': 'http://turn.example/turn'};
    expect(await relays.isOffered(_Chat(['wss://turn.example'])), isFalse);

    answers['https://odd.example'] = {'turn': 'https://turn.example/turn'};
    answers['https://turn.example/turn'] = {
      'iceServers': [
        {'urls': 'stun:turn.example'},
        {'urls': 'https://turn.example', 'username': 'a', 'credential': 'b'},
        {'urls': 'turn:turn.example', 'username': 'a', 'credential': 'b'},
        {'urls': 'turn:turn.example', 'username': 1, 'credential': 'b'},
      ],
    };
    expect(await relays.of(_Chat(['wss://odd.example'])), [
      {
        'urls': ['turn:turn.example'],
        'username': 'a',
        'credential': 'b',
      },
    ]);
  });

  group('WebRTC', () {
    const known = [
      {
        'urls': ['stun:one.example', 'stun:two.example'],
      },
    ];
    const found = [
      {
        'urls': ['turn:turn.example'],
        'username': 'a',
        'credential': 'b',
      },
    ];

    test('goes straight to the other when it can', () {
      final ice = iceSettings(known: known, found: found, hidesAddress: false)!;
      expect(ice['iceTransportPolicy'], 'all');
      expect(ice['iceServers'], [
        ...found,
        {
          'urls': ['stun:one.example'],
        },
        {
          'urls': ['stun:two.example'],
        },
      ]);
    });

    test('only goes through a server to hide the address', () {
      expect(iceSettings(known: known, found: found, hidesAddress: true), {
        'iceServers': found,
        'iceTransportPolicy': 'relay',
      });
      expect(
        iceSettings(known: known, found: const [], hidesAddress: true),
        isNull,
      );
    });

    test('is given no more servers than its plugin holds', () {
      final ice = iceSettings(
        known: known,
        found: [for (var i = 0; i < 20; i++) ...found],
        hidesAddress: false,
      )!;
      expect(ice['iceServers'], hasLength(8));
    });
  });

  test('hiding the address is there at the next launch', () async {
    final store = SqliteLocalStore.inMemory();
    addTearDown(store.close);
    final hidden = await HiddenAddress.load(store);
    expect(hidden.value, isFalse);
    await hidden.set(true);
    expect((await HiddenAddress.load(store)).value, isTrue);
    await hidden.set(false);
    expect((await HiddenAddress.load(store)).value, isFalse);
  });
}
