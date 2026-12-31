import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';

import 'storage/local_store.dart';

sealed class SelfListState<T> {
  const SelfListState();
}

final class SelfListFound<T> extends SelfListState<T> {
  final T list;
  const SelfListFound(this.list);
}

/// Relays answered and none holds a list.
final class SelfListMissing<T> extends SelfListState<T> {
  const SelfListMissing();
}

enum SelfListProblem { relaysNotRead, notDecrypted, malformed }

/// No relay answered, or the identity did not decrypt the list.
final class SelfListUnknown<T> extends SelfListState<T> {
  final SelfListProblem problem;

  /// What the relays, the signer or the parser said, in English.
  final String detail;

  const SelfListUnknown(this.problem, this.detail);
}

typedef _Version = ({String plaintext, List<List<String>> tags, int createdAt});

/// A list that one identity encrypts to itself, in a replaceable event on its
/// write relays.
///
/// The decrypted list is kept locally, so the identity decrypts each version
/// once per device.
class SelfList<T> {
  final LocalStore store;

  /// The table of [store] that keeps the list.
  final String table;
  final NostrSigner identity;
  final PublishQueue queue;
  final OutboxFetcher fetcher;

  /// Tells what each relay did, which [fetcher] does not.
  final EventFetcher events;

  /// Where the list goes when the identity has no relay list.
  final List<RelayUrl> fallbacks;

  /// Throws a [FormatException] when the plaintext is not such a list.
  final T Function(String plaintext) parse;

  /// Null for a list that is only read.
  final String Function(T list)? write;

  static const _current = 'current';

  /// The id of the last version the identity was asked to read.
  String? _asked;

  SelfList({
    required this.store,
    required this.table,
    required this.identity,
    required this.queue,
    required this.fetcher,
    required this.events,
    required this.fallbacks,
    required this.parse,
    this.write,
  });

  /// Finds the [kind] of an identity on its write relays, and on [relays],
  /// where clients look when they do not know them.
  static OutboxFetcher fetcherOf(
    int kind, {
    required RelayReqs reqs,
    required Nip65Fetcher nip65Fetcher,
    required List<RelayUrl> relays,
  }) => OutboxFetcher(
    reqs: reqs,
    kind: kind,
    nip65Fetcher: nip65Fetcher,
    relays: relays,
    // a list is read again before it is rewritten
    maxAge: Duration.zero,
  );

  Future<_Version?> _cached() async {
    final saved = await store.read(table, _current);
    if (saved == null) return null;
    final decoded = jsonDecode(saved);
    if (decoded case {
      'plaintext': final String plaintext,
      'createdAt': final int createdAt,
    }) {
      return (
        plaintext: plaintext,
        tags: [
          if (decoded['tags'] case final List tags)
            for (final tag in tags) (tag as List).cast<String>(),
        ],
        createdAt: createdAt,
      );
    }
    return null;
  }

  Future<T?> cached() async => switch (await _cached()) {
    final version? => parse(version.plaintext),
    null => null,
  };

  /// Asks the relays, and the identity only for a version newer than the
  /// cached one.
  Future<SelfListState<T>> refresh() async {
    final cached = await _cached();
    return _read(await fetcher.lookup(identity.publicKey), cached);
  }

  /// The relays that may hold a list and did not say whether they do: the write
  /// relays of the identity, or every relay asked when it has no relay list.
  ///
  /// [SelfListMissing] takes the answer of one relay, so a list may be on these.
  Future<List<RelayUrl>> silentRelays() async {
    final answers = await events
        .fetch(
          Filter(
            kinds: [fetcher.kind],
            authors: [identity.publicKey],
            limit: 1,
          ),
          from: UrlSet.fallback([
            UrlSet.outbox(identity.publicKey),
            UrlSet.explicit(fetcher.relays),
          ]),
        )
        .done;
    return [
      for (final MapEntry(key: relay, value: outcome)
          in answers.outcomes.entries)
        if (outcome.status != RelayRequestStatus.eose) relay,
    ];
  }

  /// What [event] says, which a relay just gave. Null when it is no newer than
  /// the version this device knows, or when the identity already refused it.
  Future<SelfListState<T>?> take(Nip01Event event) async {
    final cached = await _cached();
    final isKnown = cached != null && event.createdAt <= cached.createdAt;
    return isKnown || event.id == _asked
        ? null
        : _read(EventFound(event), cached);
  }

  Future<SelfListState<T>> _read(EventLookup lookup, _Version? cached) async {
    switch (lookup) {
      case EventFound(:final event)
          when cached == null || event.createdAt > cached.createdAt:
        final String plaintext;
        final T list;
        _asked = event.id;
        try {
          plaintext = event.content.isEmpty
              ? '[]'
              : await identity.decryptNip44(
                  ciphertext: event.content,
                  senderPubkey: identity.publicKey,
                );
          list = parse(plaintext);
        } on SignerRequestException catch (e) {
          return cached == null
              ? SelfListUnknown(SelfListProblem.notDecrypted, '$e')
              : SelfListFound(parse(cached.plaintext));
        } on FormatException catch (e) {
          return SelfListUnknown(SelfListProblem.malformed, e.message);
        }
        await _remember((
          plaintext: plaintext,
          tags: event.tags,
          createdAt: event.createdAt,
        ));
        return SelfListFound(list);
      case EventUnavailable(:final reason) when cached == null:
        return SelfListUnknown(SelfListProblem.relaysNotRead, reason);
      case EventNotFound() when cached == null:
        return const SelfListMissing();
      default:
        return SelfListFound(parse(cached!.plaintext));
    }
  }

  /// Puts [list] in place of the version this device knows, whose public tags
  /// stay. Costs the identity one encryption and one signature.
  Future<void> publish(T list) async {
    final previous = await _cached();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final plaintext = write!(list);
    final event = await identity.sign(
      Nip01Event(
        pubkey: identity.publicKey,
        kind: fetcher.kind,
        tags: previous?.tags ?? const [],
        // a relay keeps the newer of two versions
        createdAt: previous == null || now > previous.createdAt
            ? now
            : previous.createdAt + 1,
        content: await identity.encryptNip44(
          plaintext: plaintext,
          recipientPubkey: identity.publicKey,
        ),
      ),
    );
    await _remember((
      plaintext: plaintext,
      tags: event.tags,
      createdAt: event.createdAt,
    ));
    await queue.publish(
      event,
      relaySet: UrlSet.fallback([
        UrlSet.outbox(identity.publicKey),
        UrlSet.explicit(fallbacks),
      ]),
      account: identity.publicKey,
    );
  }

  Future<void> _remember(_Version version) => store.write(table, {
    _current: jsonEncode({
      'plaintext': version.plaintext,
      'tags': version.tags,
      'createdAt': version.createdAt,
    }),
  });
}
