import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/nostr_posts.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/message_cards.dart';

final _id = 'a' * 64;
final _note = Note(_id).encode();

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  String shown(String text) => nameCards(en, text);

  test('a post is named after what its address says it is', () {
    String event(int? kind) =>
        'nostr:${Nevent(eventId: _id, kind: kind).encode()}';
    String address(int kind) =>
        'nostr:${Naddr(identifier: 'gem', pubkey: _id, kind: kind).encode()}';
    expect(shown('nostr:$_note'), 'Public note');
    expect(shown(event(1)), 'Public note');
    expect(shown(event(30023)), 'Article');
    expect(shown(address(30023)), 'Article');
    expect(shown(event(20)), 'Post');
    expect(shown(event(null)), 'Post');
    expect(shown(address(30402)), 'Post');
  });

  test('a post is found in a sentence, with the marks around it', () {
    expect(shown('See nostr:$_note, please'), 'See Public note, please');
    expect(shown('See $_note.'), 'See Public note.');
    expect(shown('`nostr:$_note`\n$_note'), 'Public note\nPublic note');
    expect(postsIn(_note).single.address, Uri.parse('nostr:$_note'));
  });

  test('people, private messages, web addresses and what does not read as an '
      'address stay as they are', () {
    for (final text in [
      'nostr:${Npub(_id).encode()}',
      'nostr:${Nprofile(pubkey: _id).encode()}',
      for (final kind in [14, 15])
        'nostr:${Nevent(eventId: _id, kind: kind).encode()}',
      'https://njump.me/$_note',
      'https://example.com/?id=nostr:$_note',
      'web+nostr:$_note',
      '${_note}qq',
      'note1',
    ]) {
      expect(shown(text), text);
    }
  });
}
