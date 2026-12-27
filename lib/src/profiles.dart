import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/foundation.dart';

class Profile {
  /// What shows: the name the user gave them, or else [publicName].
  final String? name;

  /// The name they gave themselves.
  final String? publicName;
  final String? picture;

  /// The name@domain address they claim (NIP-05), which nothing checked.
  final String? address;

  const Profile({this.name, this.picture, this.address}) : publicName = name;

  const Profile._(this.name, this.publicName, this.picture, this.address);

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
      address: text('nip05'),
    );
  }

  /// All the names they are found by.
  Set<String> get names => {?name, ?publicName};

  /// The same, as shows someone the user calls [given].
  Profile underName(String given) =>
      Profile._(given, publicName, picture, address);
}

extension ProfileNames on Profiles {
  /// What [pubkey] is called now: a name, or their shortened npub.
  String nameOf(String pubkey) => known(pubkey)?.name ?? shortNpub(pubkey);
}

/// The names and pictures of the people the user talks to, read from their
/// kind 0. Its listeners hear of each profile once read, and of those this
/// device rewrites.
class Profiles extends ChangeNotifier {
  final MetadataFetcher _fetcher;
  final MetadataFetcher? _indexed;
  final bool Function(String pubkey)? _isStranger;
  final _lookups = <String, Future<Profile?>>{};
  final _known = <String, Profile>{};
  final _shown = <String>{};

  /// [indexed] looks for those [isStranger] tells, and asks the indexers
  /// alone: a relay a stranger names may be theirs, and would learn who looks.
  Profiles(this._fetcher, {this._indexed, this._isStranger})
    : assert((_indexed == null) == (_isStranger == null));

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

  /// Shows [profile], which a search gave, until the one of [pubkey] is read.
  void showMeanwhile(String pubkey, Profile profile) {
    if (_known.containsKey(pubkey)) return;
    _known[pubkey] = profile;
    notifyListeners();
  }

  /// Reads the profiles of [pubkeys] that are not known, and shows each until
  /// [of] reads it. Only the indexers are asked: the relays of hundreds of
  /// people would be as many connections.
  Future<void> readMeanwhile(Iterable<String> pubkeys) async {
    final fetcher = _indexed ?? _fetcher;
    var isAnyRead = false;
    await Future.wait([
      for (final pubkey in pubkeys)
        if (!_known.containsKey(pubkey))
          fetcher.watch(pubkey).forEach((event) {
            if (_lookups.containsKey(pubkey) && _known.containsKey(pubkey)) {
              return;
            }
            _known[pubkey] = Profile.fromContent(event.content);
            isAnyRead = true;
          }),
    ]);
    if (isAnyRead) notifyListeners();
  }

  Future<Profile?> _load(String pubkey) async {
    final fetcher = _isStranger?.call(pubkey) ?? false ? _indexed! : _fetcher;
    final event = await fetcher.fetch(pubkey);
    // a relay may still give the version before the one this device wrote
    if (_shown.contains(pubkey)) return _known[pubkey];
    if (event == null) {
      // asked again by the next widget that shows this pubkey
      _lookups.remove(pubkey);
      return _known[pubkey];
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
