import 'package:dostr_core/dostr_core.dart';

import 'chat/file_servers.dart';

typedef AddressedEvent = ({Nip01Event event, List<RelayUrl> relays});

/// What a new identity publishes for others to write to it: its relay list
/// (kind 10002), which names [relays], where it receives messages (kind
/// 10050), [messageRelays], and where it receives files (kind 11708),
/// [inboxServers], when there are some.
///
/// The relay list also goes to [indexers], where clients look for it. The
/// list of message relays goes to the relays it names, which may take
/// messages only for who has such a list there, and to [relays], where
/// senders look for it, as the list of inbox servers does.
Future<List<AddressedEvent>> newIdentityLists({
  required NostrSigner signer,
  required List<RelayUrl> relays,
  required List<RelayUrl> messageRelays,
  List<String> inboxServers = const [],
  required List<RelayUrl> indexers,
}) async {
  Future<Nip01Event> list(int kind, String tag, List<String> values) =>
      signer.sign(
        Nip01Event(
          pubkey: signer.publicKey,
          kind: kind,
          tags: [
            for (final value in values) [tag, value],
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
    if (inboxServers.isNotEmpty)
      (
        event: await list(kInboxServersKind, 'server', inboxServers),
        relays: {...relays, ...indexers}.toList(),
      ),
  ];
}
