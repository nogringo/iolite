import 'package:dostr_core/dostr_core.dart';

typedef AddressedEvent = ({Nip01Event event, List<RelayUrl> relays});

/// What a new identity publishes for others to write to it: its relay list
/// (kind 10002), which names [relays], and where it receives messages (kind
/// 10050), [messageRelays].
///
/// The relay list also goes to [indexers], where clients look for it. The
/// other one goes to the relays it names, which may take messages only for who
/// has such a list there, and to [relays], where senders look for it.
Future<List<AddressedEvent>> newIdentityLists({
  required NostrSigner signer,
  required List<RelayUrl> relays,
  required List<RelayUrl> messageRelays,
  required List<RelayUrl> indexers,
}) async {
  Future<Nip01Event> list(int kind, String tag, List<RelayUrl> relays) =>
      signer.sign(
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
    (
      event: await list(10002, 'r', relays),
      relays: {...relays, ...indexers}.toList(),
    ),
    (
      event: await list(10050, 'relay', messageRelays),
      relays: {...messageRelays, ...relays}.toList(),
    ),
  ];
}
