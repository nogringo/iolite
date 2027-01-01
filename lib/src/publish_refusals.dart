import 'dart:async';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:flutter/foundation.dart';

/// What [relay] answered when it turned the event of [record] down, null when
/// it took it or may still do. Empty when it did not let the key in, which the
/// queue says in its own words.
String? refusalIn(QueuedPublish record, RelayUrl relay) {
  if (record.unreachableRounds.containsKey(relay)) return null;
  final error = record.terminalErrors[relay] ?? record.lastErrors[relay];
  if (error == null || _notRefusals.any(error.startsWith)) return null;
  return error == RelayFailureKind.authenticationFailed.name ? '' : error;
}

/// What each relay of [record] answered once none is expected to take it soon:
/// those that refused the event, and with null those that do not answer. Null
/// while one may still take it. The queue goes on asking either way.
Map<RelayUrl, String?>? answersIn(QueuedPublish record) {
  if (record.pendingRelaySet != null) return null;
  final answers = <RelayUrl, String?>{};
  for (final relay in record.relays) {
    // it wants to know who sends, which another key may tell it
    if (record.identityRefusals.containsKey(relay)) return null;
    final refusal = refusalIn(record, relay);
    final rounds = record.unreachableRounds[relay] ?? 0;
    if (refusal == null && rounds < _silentRounds) return null;
    answers[relay] = refusal;
  }
  return answers.isEmpty ? null : answers;
}

/// Whether a relay that gave [refusal] to an unknown sender may take the event
/// from someone it knows. NIP-42 has `restricted:` for it, and torii answers
/// `blocked:`.
bool mayDependOnSender(String refusal) =>
    refusal.isEmpty || _aboutSender.any(refusal.startsWith);

const _aboutSender = ['auth-required:', 'restricted:', 'blocked:'];

/// About a minute, with the backoff of the queue.
const _silentRounds = 3;

/// Whether a relay turned an event down, and would again.
bool refusesForGood(RelayPublishOutcome outcome) => switch (outcome.status) {
  RelayPublishStatus.refused => !_mayTakeLater.any(outcome.message.startsWith),
  RelayPublishStatus.failed =>
    outcome.failure?.kind == RelayFailureKind.authenticationFailed ||
        outcome.failure?.kind == RelayFailureKind.messageTooLong,
  _ => false,
};

const _mayTakeLater = ['rate-limited:', 'error:', kUnheard];

/// NIP-01: how a relay that takes an ephemeral event says that nobody listened
/// for it.
const kUnheard = 'mute:';

/// The errors of the queue that say nothing against the event or its key.
const _notRefusals = [
  'timed out',
  'no response',
  'failed',
  'unreachable',
  'connectionLost',
  'connectionFull',
  'requestEnded',
  'cannotSign',
  'noBoundConnection',
  'rate-limited:',
  'error:',
  'duplicate:',
  'replaced:',
  'deleted:',
  'expired:',
];

/// Which relays refuse the profile and the lists of an identity, from what
/// they answered to the last version of each that was sent to them.
///
/// The queue forgets an answer after 30 days.
class ProfileRefusals extends ChangeNotifier {
  final PublishQueue queue;

  /// The pubkey of the identity.
  final String identity;

  /// By the id of their event, as [_watches].
  final _records = <String, QueuedPublish>{};
  final _watches = <String, StreamSubscription<QueuedPublish?>>{};
  StreamSubscription<List<QueuedPublish>>? _pending;
  var _disposed = false;

  ProfileRefusals({required this.queue, required this.identity});

  Future<void> open() async {
    _pending = queue.watchPending().listen((sent) => sent.forEach(_follow));
    final sent = await queue.listAll();
    if (!_disposed) sent.forEach(_follow);
  }

  /// What [relay] said when it refused the profile or a list, null when it
  /// has them all as far as this device knows, or is being asked again.
  String? refusalOf(RelayUrl relay) =>
      _lastSentTo(relay)
          .map((record) => _refusalIn(record, relay))
          .nonNulls
          .firstOrNull;

  /// Sends [relay] again what it refused. The identity signs nothing.
  Future<void> retry(RelayUrl relay) async {
    final refused = [
      for (final record in _lastSentTo(relay))
        if (_refusalIn(record, relay) != null) record.id,
    ];
    for (final id in refused) {
      await queue.republish(id, relay: relay, account: identity);
    }
  }

  void _follow(QueuedPublish record) {
    final event = record.event;
    if (record.account != identity ||
        event.pubkey != identity ||
        !EventKindClassification.isReplaceableKind(event.kind)) {
      return;
    }
    _watches[record.id] ??= queue.watch(record.id, account: identity).listen((
      record,
    ) {
      if (record == null) {
        _records.remove(event.id);
      } else {
        _records[event.id] = record;
      }
      notifyListeners();
    });
  }

  /// The last version of the profile and of each list that went to [relay].
  Iterable<QueuedPublish> _lastSentTo(RelayUrl relay) {
    final last = <int, QueuedPublish>{};
    for (final record in _records.values) {
      if (!record.relays.contains(relay)) continue;
      final Nip01Event(:kind, :createdAt) = record.event;
      final other = last[kind];
      if (other == null || createdAt > other.event.createdAt) {
        last[kind] = record;
      }
    }
    return last.values;
  }

  static String? _refusalIn(QueuedPublish record, RelayUrl relay) {
    final isAskedAgain = record.forcedRelays?.contains(relay) ?? false;
    // it wanted to know who sends while another identity was logged in
    final knewNobody = record.identityRefusals.containsKey(relay);
    return isAskedAgain || knewNobody ? null : refusalIn(record, relay);
  }

  @override
  void dispose() {
    _disposed = true;
    _pending?.cancel();
    for (final watch in _watches.values) {
      watch.cancel();
    }
    super.dispose();
  }
}
