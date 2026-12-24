import 'dart:convert';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:iolite/src/chat/models.dart';

const _factory = Bip340SignerFactory();

Future<void> main(List<String> args) async {
  final me = _factory.create('1' * 64);
  final alice = _factory.create('2' * 64);
  final bob = _factory.create('3' * 64);
  Future<Nip01Event> wrap(NostrSigner from, int kind, String content, List<List<String>> tags) =>
      GiftWrap(signer: () => from, eventVerifier: Bip340EventVerifier(), signerFactory: _factory)
          .toGiftWrap(
            rumor: Nip01Event(pubkey: from.publicKey, kind: kind, tags: tags, content: content, createdAt: 1800000000),
            recipientPubkey: me.publicKey,
          );
  final fixture = {
    'me': {'secret': '1' * 64, 'pubkey': me.publicKey},
    'alice': alice.publicKey,
    'bob': bob.publicKey,
    'conversationWithAlice': conversationIdOf({me.publicKey, alice.publicKey}),
    'group': conversationIdOf({me.publicKey, alice.publicKey, bob.publicKey}),
    'wraps': {
      'text': (await wrap(alice, 14, 'Hello **there**, see [this](https://example.com)', [['p', me.publicKey]])).toJson(),
      'group': (await wrap(alice, 14, '', [['p', me.publicKey], ['p', bob.publicKey], ['subject', ' Trip   to\nRome ']])).toJson(),
      'file': (await wrap(alice, 15, 'https://files.example/abc', [['p', me.publicKey], ['file-type', 'image/jpeg']])).toJson(),
      'reaction': (await wrap(alice, 7, '+', [['p', me.publicKey], ['e', 'a' * 64]])).toJson(),
    },
  };
  void write(String name, Object json) =>
      File('${args.single}/$name').writeAsStringSync(const JsonEncoder.withIndent('  ').convert(json));
  write('wraps.json', fixture);

  // as callEvent and wrapCallEvent in lib/src/calls/call_signals.dart, which need Flutter
  Future<Object> call(NostrSigner from, int kind, {String content = '', String? type}) async {
    final signed = await from.sign(
      Nip01Event(
        pubkey: from.publicKey,
        kind: kind,
        tags: [
          ['p', me.publicKey],
          ['call-id', '7f0c1c1e-5f0a-4c8e-9d57-2f1f6f3f9a10'],
          if (type != null) ['call-type', type],
          ['alt', 'WebRTC call'],
        ],
        content: content,
        createdAt: 1800000000,
      ),
    );
    final key = _factory.createWithNewKeyPair();
    final wrap = await key.sign(
      Nip01Event(
        pubkey: key.publicKey,
        kind: 21059,
        tags: [
          ['p', me.publicKey],
        ],
        content: await key.encryptNip44(plaintext: signed.toJsonString(), recipientPubkey: me.publicKey),
      ),
    );
    return wrap.toJson();
  }

  write('calls.json', {
    'offer': await call(alice, 25050, content: 'v=0\r\n"é/\u2028"\r\n', type: 'voice'),
    'videoOffer': await call(alice, 25050, content: 'v=0\r\n', type: 'video'),
    'candidate': await call(alice, 25052, content: '{"candidate":"candidate:1"}'),
    'hangup': await call(alice, 25053),
    'hangupOfBob': await call(bob, 25053),
    'answerElsewhere': await call(me, 25051, content: 'v=0\r\n'),
    'rejectElsewhere': await call(me, 25054),
  });
}
