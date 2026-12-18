import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';

class IdentityNotPublishedException implements Exception {
  /// What each relay that did not take an event answered, in English.
  final Set<String> reasons;

  const IdentityNotPublishedException(this.reasons);

  String get message =>
      'None of your relays took your relay lists. ${reasons.join('. ')}';

  @override
  String toString() => message;
}

typedef PublishedEvent = ({Nip01Event event, List<RelayUrl> relays});

/// Publishes what a new identity needs for others to find it and write to it:
/// its profile when it has a [name], its relay list (kind 10002) and where it
/// receives messages (kind 10050).
///
/// The profile and the relay list also go to [indexers], where clients look
/// for them. Throws an [IdentityNotPublishedException] unless one of [relays]
/// took the relay list and one took the DM relay list, and a
/// [FormatException] when no entry of [relays] is a relay address.
Future<List<PublishedEvent>> publishNewIdentity({
  required NostrSigner signer,
  required String name,
  required List<String> relays,
  required RelayPublishes publishes,
  required List<RelayUrl> indexers,
  Duration timeout = const Duration(seconds: 8),
}) async {
  final own = relays.map(RelayUrl.tryParse).nonNulls.toSet().toList();
  if (own.isEmpty) {
    throw const FormatException('Give at least one relay address');
  }
  final everywhere = {...own, ...indexers}.toList();
  final pubkey = signer.publicKey;

  final profile = name.isEmpty
      ? null
      : await signer.sign(
          Nip01Event(
            pubkey: pubkey,
            kind: 0,
            content: jsonEncode({'name': name}),
          ),
        );
  final relayList = await signer.sign(
    Nip01Event(
      pubkey: pubkey,
      kind: 10002,
      tags: [
        for (final relay in own) ['r', relay],
      ],
      content: '',
    ),
  );
  final dmRelays = await signer.sign(
    Nip01Event(
      pubkey: pubkey,
      kind: 10050,
      tags: [
        for (final relay in own) ['relay', relay],
      ],
      content: '',
    ),
  );

  final published = <PublishedEvent>[
    if (profile != null) (event: profile, relays: everywhere),
    (event: relayList, relays: everywhere),
    (event: dmRelays, relays: own),
  ];
  final outcomes = await Future.wait([
    for (final (:event, :relays) in published)
      publishes.publish(event, relays: relays, timeout: timeout).done,
  ]);

  bool tookBy(Nip01Event event) {
    final outcome = outcomes[published.indexWhere((p) => p.event == event)];
    return own.any(
      (relay) => outcome[relay]?.status == RelayPublishStatus.accepted,
    );
  }

  if (!tookBy(relayList) || !tookBy(dmRelays)) {
    final reasons = {
      for (final outcome in outcomes)
        for (final MapEntry(key: relay, :value) in outcome.entries)
          if (own.contains(relay) &&
              value.status != RelayPublishStatus.accepted)
            '$relay: ${value.message.isEmpty ? value.status.name : value.message}',
    };
    throw IdentityNotPublishedException(reasons);
  }
  return published;
}
