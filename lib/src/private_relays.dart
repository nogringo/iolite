import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';

/// NIP-37: where an identity keeps its private events. iolite kept the data
/// there before its data keys had relay lists, and only reads it since.
const kPrivateRelaysKind = 10013;

/// The relays that the plaintext of a kind 10013 names, a JSON array of tags.
List<RelayUrl> privateRelaysIn(String plaintext) {
  final decoded = jsonDecode(plaintext);
  if (decoded is! List) {
    throw const FormatException(
      'The private relay list is not an array of tags',
    );
  }
  return {
    for (final tag in decoded)
      if (tag case ['relay', final String url, ...]) ?RelayUrl.tryParse(url),
  }.toList();
}
