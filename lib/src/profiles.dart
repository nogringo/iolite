import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/foundation.dart';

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
/// kind 0. Its listeners hear of each profile once read, and of those this
/// device rewrites.
class Profiles extends ChangeNotifier {
  final MetadataFetcher _fetcher;
  final _lookups = <String, Future<Profile?>>{};
  final _known = <String, Profile>{};
  final _shown = <String>{};

  Profiles(this._fetcher);

  /// The profile of [pubkey] once it was read, without waiting for it.
  Profile? known(String pubkey) => _known[pubkey];

  Future<Profile?> of(String pubkey) => _lookups[pubkey] ??= _load(pubkey);

  /// Shows [event], a kind 0 this device published, without waiting for a
  /// relay to give it back.
  void show(Nip01Event event) {
    _shown.add(event.pubkey);
    final profile = _known[event.pubkey] = Profile.fromContent(event.content);
    _lookups[event.pubkey] = Future.value(profile);
    notifyListeners();
  }

  Future<Profile?> _load(String pubkey) async {
    final event = await _fetcher.fetch(pubkey);
    // a relay may still give the version before the one this device wrote
    if (_shown.contains(pubkey)) return _known[pubkey];
    if (event == null) {
      // asked again by the next widget that shows this pubkey
      _lookups.remove(pubkey);
      return null;
    }
    final profile = _known[pubkey] = Profile.fromContent(event.content);
    notifyListeners();
    return profile;
  }
}

final _address = RegExp(r'n(?:pub|profile)1[02-9ac-hj-np-z]+');

/// Who the first npub or nprofile in [text] names: alone, in a `nostr:` link
/// (NIP-21) or in the link of a web client. Null without one.
String? pubkeyIn(String text) {
  final address = _address.firstMatch(text.toLowerCase())?[0];
  return switch (address == null ? null : Nip19Entity.tryDecode(address)) {
    Npub(:final pubkey) || Nprofile(:final pubkey) => pubkey,
    _ => null,
  };
}

String shortNpub(String pubkey) {
  final npub = Npub(pubkey).encode();
  return '${npub.substring(0, 10)}...${npub.substring(npub.length - 4)}';
}
