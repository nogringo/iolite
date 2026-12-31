import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';

import 'message_relays.dart';

/// Whether the people the user writes to can be reached, as the relays last
/// said where each of them receives messages.
class RecipientRelays {
  final RelayReqs reqs;

  /// Finds where someone receives messages, from what it read not long ago
  /// when there is such a thing.
  final DmRelaysFetcher fetcher;

  /// The identity.
  final String me;

  /// Whether a pubkey came to the user, who neither talks to them nor follows
  /// them.
  final bool Function(String pubkey) isStranger;
  final void Function() onChanged;

  /// Asks the relays each time, and shares what it finds with [fetcher].
  late final _newest = DmRelaysFetcher(
    reqs: reqs,
    nip65Fetcher: switch (fetcher.nip65Fetcher) {
      final nip65? => Nip65Fetcher(
        reqs: reqs,
        relays: nip65.relays,
        cache: nip65.cache,
        checks: nip65.checks,
        maxAge: Duration.zero,
      ),
      null => null,
    },
    relays: fetcher.relays,
    cache: fetcher.cache,
    checks: fetcher.checks,
    maxAge: Duration.zero,
  );

  /// Asks the indexers alone, for strangers: a relay they name may be theirs,
  /// and would learn when the user reads them.
  late final _indexed = DmRelaysFetcher(
    reqs: reqs,
    relays: fetcher.relays,
    cache: fetcher.cache,
    maxAge: Duration.zero,
  );

  /// Those no relay takes messages for, as relays answered.
  final _unreachable = <String>{};

  /// Those who have no kind 10050, and whose messages go to the relays of
  /// their kind 10002.
  final _unannounced = <String>{};

  RecipientRelays({
    required this.reqs,
    required this.fetcher,
    required this.me,
    required this.isStranger,
    required this.onChanged,
  });

  bool isUnreachable(String pubkey) => _unreachable.contains(pubkey);

  Set<String> unreachableAmong(Set<String> pubkeys) =>
      pubkeys.intersection(_unreachable);

  Set<String> unannouncedAmong(Set<String> pubkeys) =>
      pubkeys.intersection(_unannounced);

  /// False when nobody among [pubkeys] would get a message.
  bool reachesAny(Set<String> pubkeys) => !_unreachable.containsAll(pubkeys);

  /// Finds out where [pubkeys] receive messages, and which of them say it.
  /// With [refresh], the relays are asked again even if they just answered.
  /// Gives the relays of those it found out about.
  Future<Map<String, List<RelayUrl>>> find(
    Set<String> pubkeys, {
    bool refresh = false,
  }) async {
    final relaysOf = <String, List<RelayUrl>>{};
    final strangers = pubkeys.where(isStranger).toSet();
    final (known, indexed) = await (
      lookUpMessageRelays(
        pubkeys.difference({me, ...strangers}),
        refresh ? _newest : fetcher,
      ),
      lookUpMessageRelays(strangers, _indexed),
    ).wait;
    for (final MapEntry(key: pubkey, value: found) in {
      ...known,
      ...indexed,
    }.entries) {
      if (found == null) continue;
      final (:relays, :isAnnounced) = found;
      // their own relays may have a kind 10050
      if (!isAnnounced && strangers.contains(pubkey)) continue;
      relaysOf[pubkey] = relays;
      _unreachable.remove(pubkey);
      _unannounced.remove(pubkey);
      if (relays.isEmpty) {
        _unreachable.add(pubkey);
      } else if (!isAnnounced) {
        _unannounced.add(pubkey);
      }
    }
    onChanged();
    return relaysOf;
  }
}
