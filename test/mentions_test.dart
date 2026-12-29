import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/mentions.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/message_cards.dart';

final _bob = 'b' * 64;
final _npub = Npub(_bob).encode();
final _nprofile = Nprofile(pubkey: _bob).encode();

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  String shown(String text, {String name = 'Bob'}) =>
      wordsOf(en, text, (pubkey) => pubkey == _bob ? name : pubkey);

  test('people go by their name in the sentence', () {
    expect(shown('ask nostr:$_npub, please'), 'ask Bob, please');
    expect(shown('ask nostr:$_nprofile.'), 'ask Bob.');
    expect(shown("$_npub's boat\n@$_npub"), "Bob's boat\n@Bob");
    expect(shown('**nostr:$_npub** _${_npub}_'), 'Bob Bob');
    final mention = mentionsIn('ask nostr:$_nprofile').single;
    expect(mention.pubkey, _bob);
    expect(mention.address, Uri.parse('nostr:$_nprofile'));
  });

  test('a name keeps what looks like a mark', () {
    expect(shown('ask nostr:$_npub', name: '*Bob* `1`'), 'ask *Bob* `1`');
  });

  test('what holds the address of a person without being one stays', () {
    for (final text in [
      'https://njump.me/$_npub',
      'https://example.com/?id=nostr:$_npub',
      'web+nostr:$_npub',
      '$_npub@npub.cash',
      '$_npub.nsite.lol',
      '${_npub}qq',
      'npub1',
    ]) {
      expect(shown(text), text);
    }
    expect(shown('`$_npub`'), _npub);
  });
}
