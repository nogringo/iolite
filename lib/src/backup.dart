import 'package:dostr_nip19/dostr_nip19.dart';

// by length: pasting on one line glues each key to the words after it
final _nsec = RegExp('nsec1[02-9ac-hj-np-z]{58}');

/// The private keys [text] holds, each once, in order. In a backup of iolite
/// the first is the identity's, and the others are its data keys.
///
/// Throws a [FormatException] when there is none, or when one is damaged.
List<String> privateKeysIn(String text) {
  final found = _nsec.allMatches(text).map((match) => match[0]!).toSet();
  return [
    for (final nsec in found.isEmpty ? {text.trim()} : found)
      Nsec.decode(nsec).privateKey,
  ];
}
