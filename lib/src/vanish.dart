import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip11/dostr_nip11.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';

import 'deletions.dart';

const kVanishKind = 62;

/// A request to vanish (NIP-62): [relays] are asked to erase all that [signer]
/// published so far.
typedef VanishRequest = ({
  Nip01Event event,
  NostrSigner signer,
  List<RelayUrl> relays,

  /// Those of [relays] that do not say they follow NIP-62, and get [deletions]
  /// too.
  Set<RelayUrl> unaware,
  List<Nip01Event> deletions,
});

/// What became of a request to vanish, in numbers of relays. Those that are
/// not counted refused.
typedef VanishResult = ({
  int asked,

  /// Took the request, and say that they follow it.
  int erased,

  /// Took the deletions of what iolite knows of, and nothing says that they
  /// erase the rest.
  int partial,

  /// Did not answer, and are asked again.
  int silent,
});

/// Those of [relays] whose NIP-11 document does not list NIP-62, or was not
/// read. They may well accept a request to vanish: they keep it like any other
/// event and erase nothing.
Future<Set<RelayUrl>> relaysUnawareOfVanish(
  Iterable<RelayUrl> relays,
  RelayInfoRepository infos,
) async {
  Future<bool> isAware(RelayUrl relay) async {
    try {
      final info = await infos.getRelayInfo(relay);
      return info?.supportsNip(kVanishKind) ?? false;
    } catch (_) {
      return false;
    }
  }

  final all = relays.toSet();
  final aware = await Future.wait(all.map(isAware));
  return {
    for (final (i, relay) in all.indexed)
      if (!aware[i]) relay,
  };
}

/// The request names [relays] alone, unless it is for every relay there is
/// with [everywhere]: then whoever gets it may pass it on. The relays that are
/// [unaware] of NIP-62 are asked to delete [known] too.
Future<VanishRequest> signVanishRequest(
  NostrSigner signer,
  List<RelayUrl> relays, {
  bool everywhere = false,
  Set<RelayUrl> unaware = const {},
  Iterable<DeletionTarget> known = const [],
}) async {
  // first: a relay that follows the request after all erases them with the rest
  final deletions = unaware.isEmpty
      ? const <Nip01Event>[]
      : await signDeletions(signer, known);
  final event = await signer.sign(
    Nip01Event(
      pubkey: signer.publicKey,
      kind: kVanishKind,
      tags: [
        if (everywhere)
          ['relay', 'ALL_RELAYS']
        else
          for (final relay in relays) ['relay', relay],
      ],
      content: '',
    ),
  );
  return (
    event: event,
    signer: signer,
    relays: relays,
    unaware: unaware,
    deletions: deletions,
  );
}

enum _Answer { accepted, refused, silent }

/// Sends requests to vanish now, and waits for the relays to answer.
class VanishSender {
  final RelayManager relayManager;
  final RelayPublishes publishes;

  /// Asks again the relays that did not answer.
  final PublishQueue queue;
  final Duration timeout;

  VanishSender({
    required this.relayManager,
    required this.publishes,
    required this.queue,
    required this.timeout,
  });

  /// Sends [request], then its deletions. With [onlyIfAccepted], gives null
  /// when no relay accepts the request, and sends nothing else, now or later.
  Future<VanishResult?> send(
    VanishRequest request, {
    bool onlyIfAccepted = false,
  }) async {
    final (:event, :signer, :relays, :unaware, :deletions) = request;
    final answers = Map.fromIterables(
      relays,
      await Future.wait(relays.map((relay) => _ask(relay, event, signer))),
    );
    final accepted = {
      for (final relay in relays)
        if (answers[relay] == _Answer.accepted) relay,
    };
    if (onlyIfAccepted && accepted.isEmpty) return null;

    final silent = {
      for (final relay in relays)
        if (answers[relay] == _Answer.silent) relay,
    };
    final missed = {
      event: [...silent],
      for (final deletion in deletions) deletion: <RelayUrl>[],
    };
    var partial = 0;
    Future<void> askToDelete(RelayUrl relay) async {
      var taken = 0;
      for (final deletion in deletions) {
        final answer = silent.contains(relay)
            ? _Answer.silent
            : await _ask(relay, deletion, signer);
        switch (answer) {
          case _Answer.accepted:
            taken++;
          case _Answer.refused:
            break;
          case _Answer.silent:
            silent.add(relay);
            missed[deletion]!.add(relay);
        }
      }
      if (deletions.isNotEmpty && taken == deletions.length) partial++;
    }

    await Future.wait(relays.where(unaware.contains).map(askToDelete));
    for (final MapEntry(key: event, value: relays) in missed.entries) {
      if (relays.isEmpty) continue;
      // under no account: erasing one drops what it had to send
      await queue.publish(event, relaySet: UrlSet.explicit(relays));
    }
    return (
      asked: relays.length,
      erased: accepted.difference(unaware).length,
      partial: partial,
      silent: silent.length,
    );
  }

  Future<_Answer> _ask(
    RelayUrl relay,
    Nip01Event event,
    NostrSigner signer,
  ) async {
    // a relay that just failed would not be tried otherwise
    final connection = await relayManager.connectRelay(
      relay,
      connectTimeout: timeout,
    );
    if (!connection.connected) return _Answer.silent;
    final sent = publishes.publish(
      event,
      relays: [relay],
      auth: AuthPolicy.allow(signer),
      timeout: timeout,
    );
    final outcome = (await sent.done)[relay];
    return switch (outcome?.status) {
      RelayPublishStatus.accepted => _Answer.accepted,
      RelayPublishStatus.refused when !_isPassing(outcome!.message) =>
        _Answer.refused,
      _ => _Answer.silent,
    };
  }

  /// A refusal that says nothing against the event.
  static bool _isPassing(String refusal) =>
      refusal.startsWith('rate-limited:') || refusal.startsWith('error:');
}
