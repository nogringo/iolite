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
  File(args.single).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(fixture));
}
