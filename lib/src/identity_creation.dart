import 'package:dostr_core/dostr_core.dart';

typedef AddressedEvent = ({Nip01Event event, List<RelayUrl> relays});

/// What a new identity publishes for others to write to it: its relay list
/// (kind 10002) and where it receives messages (kind 10050), both [relays].
///
/// The relay list also goes to [indexers], where clients look for it.
Future<List<AddressedEvent>> newIdentityLists({
  required NostrSigner signer,
  required List<RelayUrl> relays,
  required List<RelayUrl> indexers,
}) async {
  Future<Nip01Event> list(int kind, String tag) => signer.sign(
    Nip01Event(
      pubkey: signer.publicKey,
      kind: kind,
      tags: [
        for (final relay in relays) [tag, relay],
      ],
      content: '',
    ),
  );
  return [
    (event: await list(10002, 'r'), relays: {...relays, ...indexers}.toList()),
    (event: await list(10050, 'relay'), relays: relays),
  ];
}
