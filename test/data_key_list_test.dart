import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';

final _a = 'a' * 64;
final _b = 'b' * 64;
final _remote = 'c' * 64;

void main() {
  test('reads keys and bunkers', () {
    final list = DataKeyList.fromJsonString(
      jsonEncode([
        ['key', _a, 'dm'],
        ['key', _b, 'dm', 'retiring'],
        ['bunker', _b, _remote, 'wss://one', 'wss://two'],
      ]),
    );
    expect(list.activeKeysOf('dm').map((k) => k.pubkey), [_a]);
    expect(list.trustedPubkeysOf('dm'), {_a, _b});
    expect(list.bunkers[_b]!.remotePubkey, _remote);
    expect(list.bunkers[_b]!.relays, ['wss://one', 'wss://two']);
  });

  test('keeps what it does not know when rewritten', () {
    final tags = [
      ['key', _a, 'dm'],
      ['key', _b, 'mail', 'frozen'],
      ['future', 'x', 'y'],
    ];
    final list = DataKeyList.fromJsonString(
      jsonEncode([
        ...tags,
        // iolite wrote these before it used the private relays
        ['relay', 'wss://data'],
      ]),
    );
    expect(list.toTags(), tags);
    expect(list.keysOf('dm').single.pubkey, _a);
    expect(list.trustedPubkeysOf('mail'), isEmpty);
  });

  test('a bunker pointer gives a bunker url without a secret', () {
    final url = Uri.parse(
      BunkerPointer(
        remotePubkey: _remote,
        relays: ['wss://one', 'wss://two'],
      ).url,
    );
    expect(url.scheme, 'bunker');
    expect(url.host, _remote);
    expect(url.queryParametersAll['relay'], ['wss://one', 'wss://two']);
    expect(url.queryParameters.containsKey('secret'), isFalse);
  });

  test('retiring then removing a key drops its bunker', () {
    final list = const DataKeyList()
        .withKey(
          DataKey(pubkey: _a, scope: 'dm'),
          bunker: BunkerPointer(
            remotePubkey: _remote,
            relays: const ['wss://one'],
          ),
        )
        .withKey(DataKey(pubkey: _b, scope: 'dm'));
    final retiring = list.withKey(list.keysOf('dm').first.retiring());
    expect(retiring.activeKeysOf('dm').map((k) => k.pubkey), [_b]);
    expect(retiring.trustedPubkeysOf('dm'), {_a, _b});
    final removed = retiring.withoutKey(_a, 'dm');
    expect(removed.keys.single.pubkey, _b);
    expect(removed.bunkers, isEmpty);
  });

  test(
    'a conversation id does not depend on the order of its participants',
    () {
      expect(conversationIdOf([_a, _b]), conversationIdOf([_b, _a, _a]));
      expect(conversationIdOf([_a, _b]), isNot(conversationIdOf([_a])));
    },
  );
}
