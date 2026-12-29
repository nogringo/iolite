import 'profiles.dart';

typedef Mention = ({int start, int end, String pubkey, Uri address});

final _addresses = RegExp(
  // one in a web address belongs to it
  r'(?<![a-zA-Z0-9/=?&#%.+-])(?:nostr:|(?<!:))'
  '(n(?:pub|profile)1[02-9ac-hj-np-z]+)'
  // the start of npub1...@npub.cash or of npub1....nsite.lol names no one
  r'(?![a-zA-Z0-9@]|\.\w)',
);

/// The NIP-19 addresses of people in [text], in order, with or without the
/// `nostr:` of NIP-21.
List<Mention> mentionsIn(String text) => [
  for (final match in _addresses.allMatches(text))
    if (pubkeyIn(match[1]!) case final pubkey?)
      (
        start: match.start,
        end: match.end,
        pubkey: pubkey,
        address: Uri.parse('nostr:${match[1]}'),
      ),
];
