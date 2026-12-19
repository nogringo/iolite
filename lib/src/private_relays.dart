import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';

/// NIP-37: where an identity keeps its private events.
const kPrivateRelaysKind = 10013;

/// The plaintext of a kind 10013: a JSON array of tags.
class PrivateRelays {
  final List<RelayUrl> relays;

  /// The tags that name no relay, kept as they are.
  final List<List<String>> otherTags;

  const PrivateRelays(this.relays, {this.otherTags = const []});

  factory PrivateRelays.fromJsonString(String plaintext) {
    final decoded = jsonDecode(plaintext);
    if (decoded is! List) {
      throw const FormatException(
        'The private relay list is not an array of tags',
      );
    }
    final relays = <RelayUrl>{};
    final others = <List<String>>[];
    for (final raw in decoded) {
      if (raw is! List || raw.any((value) => value is! String)) continue;
      final tag = raw.cast<String>();
      if (tag case ['relay', final url, ...]) {
        if (RelayUrl.tryParse(url) case final relay?) relays.add(relay);
      } else {
        others.add(tag);
      }
    }
    return PrivateRelays(relays.toList(), otherTags: others);
  }

  String toJsonString() => jsonEncode([
    for (final relay in relays) ['relay', relay],
    ...otherTags,
  ]);

  PrivateRelays withRelays(List<RelayUrl> relays) =>
      PrivateRelays(relays, otherTags: otherTags);
}
