import 'dart:math';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';

/// No relay answered, so which servers the list of the identity names is
/// unknown.
class ServerListNotReadException implements Exception {
  /// What each relay did, in English.
  final String reason;

  const ServerListNotReadException(this.reason);

  @override
  String toString() => 'ServerListNotReadException: $reason';
}

/// The servers a kind 11708 names, as origins.
List<String> inboxServersIn(Nip01Event? list) => [
  if (list != null)
    for (final server in blossomServersOf(list)) Uri.parse('$server').origin,
];

/// Reads a list of file servers of the identity and rewrites it: where it
/// receives files (kind 11708, BUD inbox servers), or where it puts its own
/// (kind 10063, BUD-03). One signature of the identity.
class ServerListEditor {
  final NostrSigner identity;

  /// Finds the kind of list to edit. Asks the relays each time: the list is
  /// replaced whole. What is saved goes to its cache.
  final ReplaceableFetcher fetcher;
  final PublishQueue queue;

  /// Where clients look for it, besides the write relays of the identity.
  final List<RelayUrl> indexers;

  /// Told of each list [save] publishes.
  final void Function(Nip01Event list)? onSaved;

  ServerListEditor({
    required this.identity,
    required this.fetcher,
    required this.queue,
    List<RelayUrl>? indexers,
    this.onSaved,
  }) : indexers = indexers ?? defaultIndexerRelays;

  String get me => identity.publicKey;

  /// The list of the identity, null when it has none.
  ///
  /// Throws a [ServerListNotReadException] when no relay answered:
  /// rewriting the list then would erase what it says.
  Future<Nip01Event?> read() async => switch (await fetcher.lookup(me)) {
    EventFound(:final event) => event,
    EventNotFound() => null,
    EventUnavailable(:final reason) => throw ServerListNotReadException(reason),
  };

  /// Publishes [current], what [read] gave, with [servers] in place of the
  /// ones it names, and gives the new list. Its other tags stay.
  Future<Nip01Event> save({
    required Nip01Event? current,
    required List<String> servers,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final list = await identity.sign(
      Nip01Event(
        pubkey: me,
        kind: fetcher.kind,
        tags: [
          for (final server in servers.toSet()) ['server', server],
          for (final tag in current?.tags ?? const <List<String>>[])
            if (tag.isEmpty || tag[0] != 'server') tag,
        ],
        content: current?.content ?? '',
        // a relay keeps the newer of two versions
        createdAt: max(now, (current?.createdAt ?? 0) + 1),
      ),
    );
    await fetcher.cache?.save(list);
    onSaved?.call(list);
    await queue.publish(
      list,
      relaySet: UrlSet.union([UrlSet.outbox(me), UrlSet.explicit(indexers)]),
      account: me,
    );
    return list;
  }
}
