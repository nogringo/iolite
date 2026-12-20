import 'dart:math';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';

import 'chat/file_servers.dart';

/// No relay answered, so which inbox servers the identity has is unknown.
class InboxServersNotReadException implements Exception {
  /// What each relay did, in English.
  final String reason;

  const InboxServersNotReadException(this.reason);

  @override
  String toString() => 'InboxServersNotReadException: $reason';
}

/// The servers a kind 11708 names, as origins.
List<String> inboxServersIn(Nip01Event? list) => [
  if (list != null)
    for (final server in blossomServersOf(list)) Uri.parse('$server').origin,
];

/// Reads where the identity receives the files sent to it (kind 11708, BUD
/// inbox servers) and rewrites it. One signature of the identity.
class InboxServersEditor {
  final NostrSigner identity;

  /// Asks the relays each time: the list is replaced whole. What is saved
  /// goes to its cache.
  final ReplaceableFetcher fetcher;
  final PublishQueue queue;

  /// Where clients look for it, besides the write relays of the identity.
  final List<RelayUrl> indexers;

  InboxServersEditor({
    required this.identity,
    required this.fetcher,
    required this.queue,
    List<RelayUrl>? indexers,
  }) : indexers = indexers ?? defaultIndexerRelays;

  String get me => identity.publicKey;

  /// The kind 11708 of the identity, null when it has none.
  ///
  /// Throws an [InboxServersNotReadException] when no relay answered:
  /// rewriting the list then would erase what it says.
  Future<Nip01Event?> read() async => switch (await fetcher.lookup(me)) {
    EventFound(:final event) => event,
    EventNotFound() => null,
    EventUnavailable(:final reason) => throw InboxServersNotReadException(
      reason,
    ),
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
        kind: kInboxServersKind,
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
    await queue.publish(
      list,
      relaySet: UrlSet.union([UrlSet.outbox(me), UrlSet.explicit(indexers)]),
      account: me,
    );
    return list;
  }
}
