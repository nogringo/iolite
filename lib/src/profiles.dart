import 'dart:convert';

import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip19/dostr_nip19.dart';

class Profile {
  final String? name;
  final String? picture;

  const Profile({this.name, this.picture});

  /// A content that is not a JSON object reads as an empty profile.
  factory Profile.fromContent(String content) {
    final Object? decoded;
    try {
      decoded = jsonDecode(content);
    } on FormatException {
      return const Profile();
    }
    if (decoded is! Map) return const Profile();
    final json = decoded;
    String? text(String key) => switch (json[key]) {
      final String value when value.trim().isNotEmpty => value.trim(),
      _ => null,
    };
    final picture = text('picture');
    return Profile(
      name: text('display_name') ?? text('name'),
      picture: picture != null && picture.startsWith('https://')
          ? picture
          : null,
    );
  }
}

/// The names and pictures of the people the user talks to, read from their
/// kind 0.
class Profiles {
  final MetadataFetcher _fetcher;
  final _lookups = <String, Future<Profile?>>{};
  final _known = <String, Profile>{};

  Profiles(this._fetcher);

  /// The profile of [pubkey] once it was read, without waiting for it.
  Profile? known(String pubkey) => _known[pubkey];

  Future<Profile?> of(String pubkey) => _lookups[pubkey] ??= _load(pubkey);

  Future<Profile?> _load(String pubkey) async {
    final event = await _fetcher.fetch(pubkey);
    if (event == null) {
      // asked again by the next widget that shows this pubkey
      _lookups.remove(pubkey);
      return null;
    }
    return _known[pubkey] = Profile.fromContent(event.content);
  }
}

String shortNpub(String pubkey) {
  final npub = Npub(pubkey).encode();
  return '${npub.substring(0, 10)}...${npub.substring(npub.length - 4)}';
}
