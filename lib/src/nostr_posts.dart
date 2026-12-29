import 'package:dostr_nip19/dostr_nip19.dart';

import 'chat/models.dart';

/// What the address of a post says it is. The names are those the translations
/// choose by.
enum PostKind { note, article, other }

typedef FoundPost = ({int start, int end, PostKind kind, Uri address});

const _address = '((?:note|nevent|naddr)1[02-9ac-hj-np-z]+)';
final _addresses = RegExp(
  // the marks of code around an address go with it
  '(`{1,3})\\s*(?:nostr:)?$_address\\s*\\1'
  // one in a web address belongs to it
  '|(?<![\\w/=?&#%.+-])(?:nostr:|(?<!:))$_address',
);

/// The NIP-19 addresses of events in [text], in order, with or without the
/// `nostr:` of NIP-21. Those of people are left out, and so are those of
/// private messages, which nothing else can show.
List<FoundPost> postsIn(String text) => [
  for (final match in _addresses.allMatches(text))
    if ((match[2] ?? match[3])! case final address)
      if (_kindOf(address) case final kind?)
        (
          start: match.start,
          end: match.end,
          kind: kind,
          address: Uri.parse('nostr:$address'),
        ),
];

PostKind? _kindOf(String address) => switch (Nip19Entity.tryDecode(address)) {
  Note() => .note,
  Nevent(:final kind) || Naddr(:final int? kind) => switch (kind) {
    1 => .note,
    30023 => .article,
    kChatMessageKind || kFileMessageKind => null,
    _ => .other,
  },
  _ => null,
};
