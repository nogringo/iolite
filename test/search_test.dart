import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/search.dart';
import 'package:iolite/src/links.dart';

void main() {
  test('a search ignores case and accents', () {
    expect(SearchQuery('ETE').matches('Cet été à Paris'), isTrue);
    expect(SearchQuery('Été').matches('un ete de plus'), isTrue);
    expect(SearchQuery('garcon').matches('Le GARÇON'), isTrue);
    expect(SearchQuery('hiver').matches('Cet été à Paris'), isFalse);
  });

  test('every word must be in the text, in any order', () {
    expect(SearchQuery('paris ete').matches('Cet été à Paris'), isTrue);
    expect(SearchQuery('paris  hiver').matches('Cet été à Paris'), isFalse);
  });

  test('an empty search finds nothing', () {
    expect(SearchQuery('').isEmpty, isTrue);
    expect(SearchQuery(' \n ').isEmpty, isTrue);
    expect(SearchQuery(' ').matches('some text'), isFalse);
  });

  test('people are found by their names, or by the start of an npub', () {
    final pubkeys = ['b0' * 32, 'ca' * 32];
    final npub = Npub(pubkeys.last).encode();
    bool finds(String typed) =>
        SearchQuery(typed).matchesPeople(['Zoé', 'Bob'], pubkeys);

    expect(finds('zoe'), isTrue);
    expect(finds('bob zoe'), isTrue);
    expect(finds('bob carole'), isFalse);

    expect(finds(npub), isTrue);
    expect(finds('nostr:$npub'), isTrue);
    expect(finds(invitationOf(pubkeys.last)), isTrue);
    expect(finds(npub.substring(0, 12)), isTrue);
    expect(finds(Nprofile(pubkey: pubkeys.last).encode()), isTrue);
    expect(finds('bob $npub'), isTrue);
    expect(finds(Npub('da' * 32).encode()), isFalse);
    // what is inside an npub says nothing
    expect(finds(npub.substring(5, 8)), isFalse);
    expect(finds(npub.substring(20, 26)), isFalse);
    expect(finds(''), isFalse);
  });

  test('an address typed alone names someone', () {
    final pubkey = 'ca' * 32;
    final npub = Npub(pubkey).encode();
    String? named(String typed) => SearchQuery(typed).person;

    expect(named(' $npub\n'), pubkey);
    expect(named(npub.toUpperCase()), pubkey);
    expect(named('nostr:${Nprofile(pubkey: pubkey).encode()}'), pubkey);
    expect(named(invitationOf(pubkey)), pubkey);
    expect(named('$npub@example.com'), isNull);
    expect(named('bob $npub'), isNull);
    expect(named(npub.substring(0, 40)), isNull);
    expect(named(''), isNull);
  });

  test('the words are found where they are in the text', () {
    expect(SearchQuery('ete').rangesIn('Été, ete'), [(0, 3), (5, 8)]);
    expect(SearchQuery('paris ce').rangesIn('Cet été à Paris'), [
      (0, 2),
      (10, 15),
    ]);
    expect(SearchQuery('hiver').rangesIn('Cet été'), isEmpty);
  });

  test('words that overlap are found as one', () {
    expect(SearchQuery('bon bonjour jour').rangesIn('bonjour'), [(0, 7)]);
    expect(SearchQuery('ab bc').rangesIn('abc abc'), [(0, 3), (4, 7)]);
  });

  test('a letter that lowers to two keeps the others in their place', () {
    expect(SearchQuery('stanbul').rangesIn('İstanbul'), [(1, 8)]);
  });
}
