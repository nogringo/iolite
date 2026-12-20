import 'dart:math';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';

/// No relay answered, so what the relay list says is unknown.
class RelayListNotReadException implements Exception {
  /// What each relay did, in English.
  final String reason;

  const RelayListNotReadException(this.reason);

  @override
  String toString() => 'RelayListNotReadException: $reason';
}

/// The tags of a kind 10002 that names [relays], with what [current] says of
/// each: a relay it already names keeps its tag, so its `read` or `write`
/// marker, and a new one is both (NIP-65). The tags that name no relay stay.
///
/// A list needs a relay to write to: when [relays] keeps none, their markers
/// go.
List<List<String>> editedRelayListTags(
  Nip01Event? current,
  List<RelayUrl> relays,
) {
  final currentTags = current?.tags ?? const <List<String>>[];
  final named = <RelayUrl, List<String>>{};
  for (final tag in currentTags) {
    if (tag.length < 2 || tag[0] != 'r') continue;
    final relay = RelayUrl.tryParse(tag[1]);
    if (relay != null) named.putIfAbsent(relay, () => tag);
  }
  final kept = [
    for (final relay in relays.toSet()) named[relay] ?? ['r', relay],
  ];
  final writes = kept.any((tag) => tag.length < 3 || tag[2] != 'read');
  return [
    for (final tag in kept) writes ? tag : tag.sublist(0, 2),
    for (final tag in currentTags)
      if (tag.isEmpty || tag[0] != 'r') tag,
  ];
}

/// Reads the relay list (kind 10002) of the identity and rewrites it. One
/// signature of the identity.
class RelayListEditor {
  final NostrSigner identity;

  /// Asks the relays each time: the list is replaced whole, so the one
  /// rewritten must be the latest. What is saved goes to its cache.
  final Nip65Fetcher fetcher;
  final PublishQueue queue;

  /// What clients look for on the write relays of the identity. Each is
  /// copied to the relays the list gains.
  final List<ReplaceableFetcher> hosted;

  /// Where clients look for a relay list.
  final List<RelayUrl> indexers;

  /// Hears of each list [save] publishes.
  final Future<void> Function(Nip01Event list)? onSaved;

  RelayListEditor({
    required this.identity,
    required this.fetcher,
    required this.queue,
    this.hosted = const [],
    List<RelayUrl>? indexers,
    this.onSaved,
  }) : indexers = indexers ?? defaultIndexerRelays;

  String get me => identity.publicKey;

  /// The kind 10002 of the identity, null when it has none.
  ///
  /// Throws a [RelayListNotReadException] when no relay answered: rewriting
  /// the list then would erase what it says.
  Future<Nip01Event?> read() async => switch (await fetcher.lookup(me)) {
    EventFound(:final event) => event,
    EventNotFound() => null,
    EventUnavailable(:final reason) => throw RelayListNotReadException(reason),
  };

  /// Publishes [current], what [read] gave, with [relays] in place of the
  /// ones it names, and gives the new list. See [editedRelayListTags].
  ///
  /// The list goes to its relays, to the ones it leaves and to [indexers],
  /// and what [hosted] finds follows it to the write relays it gains. Throws
  /// a [FormatException] when no entry of [relays] is a relay address.
  Future<Nip01Event> save({
    required Nip01Event? current,
    required List<String> relays,
  }) async {
    final named = relays.map(RelayUrl.tryParse).nonNulls.toList();
    if (named.isEmpty) {
      throw const FormatException('Give at least one relay address');
    }
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final list = await identity.sign(
      Nip01Event(
        pubkey: me,
        kind: 10002,
        tags: editedRelayListTags(current, named),
        content: current?.content ?? '',
        // a relay keeps the newer of two versions
        createdAt: max(now, (current?.createdAt ?? 0) + 1),
      ),
    );
    final before = current == null
        ? const <RelayUrl>[]
        : writeRelaysOf(current);
    final gained = writeRelaysOf(list)
        .where((relay) => !before.contains(relay))
        .toList();
    // read before the new list changes where they are looked for
    final followers = gained.isEmpty
        ? const <Nip01Event?>[]
        : await Future.wait([for (final fetcher in hosted) fetcher.fetch(me)]);

    await fetcher.cache?.save(list);
    await queue.publish(
      list,
      relaySet: UrlSet.explicit(
        {...allRelaysOf(list), ...before, ...indexers}.toList(),
      ),
      account: me,
    );
    for (final event in followers.nonNulls) {
      await queue.publish(
        event,
        relaySet: UrlSet.explicit(gained),
        account: me,
      );
    }
    await onSaved?.call(list);
    return list;
  }
}
