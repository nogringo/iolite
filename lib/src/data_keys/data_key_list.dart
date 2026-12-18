import 'dart:convert';

/// Provisional, see docs/data-keys.md.
const kDataKeyListKind = 10444;

const kDmScope = 'dm';

const _retiring = 'retiring';

/// Where a NIP-46 bunker that holds a data key is reached. No secret.
class BunkerPointer {
  final String remotePubkey;
  final List<String> relays;

  const BunkerPointer({required this.remotePubkey, required this.relays});

  String get url => Uri(
    scheme: 'bunker',
    host: remotePubkey,
    queryParameters: {'relay': relays},
  ).toString();
}

class DataKey {
  final String pubkey;
  final String scope;

  /// Null for an active key. Kept as written, so a status this client does
  /// not know survives a rewrite of the list.
  final String? status;

  const DataKey({required this.pubkey, required this.scope, this.status});

  bool get isActive => status == null;

  bool get isRetiring => status == _retiring;

  DataKey retiring() =>
      DataKey(pubkey: pubkey, scope: scope, status: _retiring);
}

/// The plaintext of the data key list: a JSON array of tags.
class DataKeyList {
  final List<DataKey> keys;
  final Map<String, BunkerPointer> bunkers;
  final List<String> relays;
  final List<List<String>> unknownTags;

  const DataKeyList({
    this.keys = const [],
    this.bunkers = const {},
    this.relays = const [],
    this.unknownTags = const [],
  });

  factory DataKeyList.fromJsonString(String plaintext) {
    final decoded = jsonDecode(plaintext);
    if (decoded is! List) {
      throw const FormatException('The data key list is not an array of tags');
    }
    final keys = <DataKey>[];
    final bunkers = <String, BunkerPointer>{};
    final relays = <String>[];
    final unknown = <List<String>>[];
    for (final raw in decoded) {
      if (raw is! List || raw.any((value) => value is! String)) continue;
      final tag = raw.cast<String>();
      switch (tag) {
        case ['key', final pubkey, final scope, ...final rest]
            when _isPubkey(pubkey) && rest.length <= 1:
          keys.add(
            DataKey(
              pubkey: pubkey,
              scope: scope,
              status: rest.isEmpty || rest.first.isEmpty ? null : rest.first,
            ),
          );
        case ['bunker', final pubkey, final remote, ...final bunkerRelays]
            when _isPubkey(pubkey) && _isPubkey(remote):
          bunkers[pubkey] = BunkerPointer(
            remotePubkey: remote,
            relays: bunkerRelays,
          );
        case ['relay', final url]:
          relays.add(url);
        default:
          unknown.add(tag);
      }
    }
    return DataKeyList(
      keys: keys,
      bunkers: bunkers,
      relays: relays,
      unknownTags: unknown,
    );
  }

  List<List<String>> toTags() => [
    for (final key in keys)
      ['key', key.pubkey, key.scope, if (key.status != null) key.status!],
    for (final MapEntry(key: pubkey, value: bunker) in bunkers.entries)
      if (keys.any((key) => key.pubkey == pubkey))
        ['bunker', pubkey, bunker.remotePubkey, ...bunker.relays],
    for (final url in relays) ['relay', url],
    ...unknownTags,
  ];

  String toJsonString() => jsonEncode(toTags());

  Iterable<DataKey> keysOf(String scope) =>
      keys.where((key) => key.scope == scope);

  Iterable<DataKey> activeKeysOf(String scope) =>
      keysOf(scope).where((key) => key.isActive);

  /// The keys whose seals are trusted for [scope]: active and retiring.
  Set<String> trustedPubkeysOf(String scope) => {
    for (final key in keysOf(scope))
      if (key.isActive || key.isRetiring) key.pubkey,
  };

  DataKeyList withKey(DataKey key, {BunkerPointer? bunker}) => DataKeyList(
    keys: [
      for (final other in keys)
        if (other.pubkey != key.pubkey || other.scope != key.scope) other,
      key,
    ],
    bunkers: {...bunkers, key.pubkey: ?bunker},
    relays: relays,
    unknownTags: unknownTags,
  );

  DataKeyList withoutKey(String pubkey, String scope) {
    final remaining = [
      for (final key in keys)
        if (key.pubkey != pubkey || key.scope != scope) key,
    ];
    return DataKeyList(
      keys: remaining,
      bunkers: {
        for (final entry in bunkers.entries)
          if (remaining.any((key) => key.pubkey == entry.key))
            entry.key: entry.value,
      },
      relays: relays,
      unknownTags: unknownTags,
    );
  }

  DataKeyList withRelays(List<String> relays) => DataKeyList(
    keys: keys,
    bunkers: bunkers,
    relays: relays,
    unknownTags: unknownTags,
  );

  static final _hex64 = RegExp(r'^[0-9a-f]{64}$');

  static bool _isPubkey(String value) => _hex64.hasMatch(value);
}
