import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';

/// NIP-78: what a data key keeps for good, one event each.
const kDataRecordKind = 78;

/// NIP-78: what a data key rewrites, one address each.
const kDataStateKind = 30078;

String addressOfState(String dataPubkey, String d) =>
    '$kDataStateKind:$dataPubkey:$d';

/// An event of [key] that only [key] reads: it signs it, and encrypts
/// [content] to itself.
Future<Nip01Event> sealData(
  NostrSigner key, {
  required int kind,
  required Map<String, Object?> content,
  required int createdAt,
  List<List<String>> tags = const [],
}) async => key.sign(
  Nip01Event(
    pubkey: key.publicKey,
    kind: kind,
    tags: tags,
    content: await key.encryptNip44(
      plaintext: jsonEncode(content),
      recipientPubkey: key.publicKey,
    ),
    createdAt: createdAt,
  ),
);

/// What [sealData] put in [event], null when it is something else.
Future<Map<String, Object?>?> openData(
  NostrSigner key,
  Nip01Event event,
) async {
  if (event.pubkey != key.publicKey) return null;
  final plaintext = await key.decryptNip44(
    ciphertext: event.content,
    senderPubkey: key.publicKey,
  );
  final Object? decoded;
  try {
    decoded = jsonDecode(plaintext);
  } on FormatException {
    return null;
  }
  return decoded is Map<String, Object?> ? decoded : null;
}
