import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_url_set/dostr_url_set.dart';

/// The relays that take the messages for someone, none when they get nothing.
/// [isAnnounced] when a kind 10050 of theirs says so.
typedef MessageRelays = ({List<RelayUrl> relays, bool isAnnounced});

/// Where each of [pubkeys] receives messages: the relays of their kind 10050
/// or, once relays answered that they have none, those their kind 10002 reads.
/// Null while no relay tells.
///
/// NIP-17 has no such fallback. A kind 10050 that names no relay is a refusal,
/// and nothing takes its place.
Future<Map<String, MessageRelays?>> lookUpMessageRelays(
  Iterable<String> pubkeys,
  DmRelaysFetcher dmRelays,
) async {
  final lists = await dmRelays.lookupAll(pubkeys);
  final unlisted = [
    for (final MapEntry(key: pubkey, value: list) in lists.entries)
      if (list is EventNotFound) pubkey,
  ];
  final relayLists = unlisted.isEmpty
      ? null
      : await dmRelays.nip65Fetcher?.lookupAll(unlisted);
  return {
    for (final MapEntry(key: pubkey, value: list) in lists.entries)
      pubkey: switch (list) {
        EventFound(:final event) => (
          relays: dmRelaysOf(event),
          isAnnounced: true,
        ),
        EventNotFound() => switch (relayLists?[pubkey]) {
          EventFound(:final event) => (
            relays: readRelaysOf(event),
            isAnnounced: false,
          ),
          EventNotFound() || null => (relays: const [], isAnnounced: false),
          EventUnavailable() => null,
        },
        EventUnavailable() => null,
      },
  };
}

/// [lists], where [UrlSet.dm] falls back as [lookUpMessageRelays] does.
/// [UrlSet.fallback] would also do it for an empty kind 10050.
UrlListFn withMessageRelayFallback(UrlListFn lists) => (pubkey, kind) async {
  final list = await lists(pubkey, kind);
  return kind == UrlListKind.dm && list is UrlListNotFound
      ? lists(pubkey, UrlListKind.inbox)
      : list;
};
