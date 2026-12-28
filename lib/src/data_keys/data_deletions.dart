import 'dart:async';
import 'dart:math';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';

import '../deletions.dart';
import 'data_events.dart';
import 'data_outbox.dart';

/// What the data keys have yet to delete from the data relays (NIP-09). It
/// waits a while for more, so that a key signs once for all of it, but for the
/// states ahead of the clock: each needs a deletion as late as itself.
class DataDeletions {
  final DataOutbox outbox;
  final PublishQueue queue;

  /// The identity, whose queue holds the deletions.
  final String account;
  final NostrSigner? Function(String dataPubkey) signerOf;

  /// How long one waits for the next ones.
  final Duration wait;
  final bool Function() isClosed;

  /// What each data key has yet to delete, as the NIP-09 tags that name it,
  /// with the earliest `created_at` a deletion of it may have.
  final _stale = <String, Map<(String, String), int>>{};
  Timer? _timer;

  DataDeletions({
    required this.outbox,
    required this.queue,
    required this.account,
    required this.signerOf,
    required this.wait,
    required this.isClosed,
  });

  /// Has [dataPubkey] delete its event [eventId].
  void deleteEvent(String dataPubkey, String eventId) =>
      _deleteLater(dataPubkey, ('e', eventId));

  /// Has [dataPubkey] delete the state it keeps under [d], up to the version of
  /// [createdAt].
  void deleteState(String dataPubkey, String d, {required int createdAt}) =>
      _deleteLater(dataPubkey, _addressTag(dataPubkey, d), from: createdAt);

  /// The state [dataPubkey] keeps under [d] stays after all.
  void keepState(String dataPubkey, String d) =>
      _stale[dataPubkey]?.remove(_addressTag(dataPubkey, d));

  static (String, String) _addressTag(String dataPubkey, String d) =>
      ('a', addressOfState(dataPubkey, d));

  void _deleteLater(String dataPubkey, (String, String) tag, {int from = 0}) {
    _stale
        .putIfAbsent(dataPubkey, () => {})
        .update(tag, (known) => max(known, from), ifAbsent: () => from);
    unawaited(outbox.forget([tag.$2]));
    _timer?.cancel();
    _timer = Timer(wait, flush);
  }

  /// Asks the data relays now. Without any, it all waits for them.
  Future<void> flush() async {
    if (isClosed() || outbox.relays.isEmpty) return;
    final stale = Map.of(_stale);
    _stale.clear();
    for (final MapEntry(key: dataPubkey, value: tags) in stale.entries) {
      final signer = signerOf(dataPubkey);
      if (signer == null || tags.isEmpty) continue;
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final byDate = <int, List<DeletionTarget>>{};
      for (final MapEntry(key: (name, value), value: from) in tags.entries) {
        byDate.putIfAbsent(max(now, from), () => []).add((
          tag: name,
          value: value,
          kind: name == 'a' ? kDataStateKind : kDataRecordKind,
        ));
      }
      for (final MapEntry(key: createdAt, value: targets) in byDate.entries) {
        final deletions = await signDeletions(
          signer,
          targets,
          createdAt: createdAt,
        );
        for (final deletion in deletions) {
          await queue.publish(
            deletion,
            relaySet: UrlSet.explicit(outbox.relays),
            account: account,
          );
        }
      }
    }
  }

  void cancel() => _timer?.cancel();
}
