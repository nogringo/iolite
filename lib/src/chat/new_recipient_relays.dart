import 'dart:async';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';

import 'deliveries.dart';
import 'models.dart';
import 'wrap_keys.dart';

/// Sends the messages that wait for relays that do not answer to the relays
/// their recipients named since. The queue only knows those they had when the
/// message left.
class NewRecipientRelays {
  final Deliveries deliveries;
  final PublishQueue queue;
  final WrapKeys wrapKeys;

  /// The identity, whose queue holds the wraps.
  final String account;

  /// Asks where people receive messages by now.
  final Future<Map<String, List<RelayUrl>>> Function(Set<String> pubkeys) find;

  /// How often it looks while a message waits.
  final Duration every;
  final Future<void> closed;
  final bool Function() isClosing;
  final Future<void> Function(Future<void> write) writing;

  Timer? _timer;

  NewRecipientRelays({
    required this.deliveries,
    required this.queue,
    required this.wrapKeys,
    required this.account,
    required this.find,
    required this.every,
    required this.closed,
    required this.isClosing,
    required this.writing,
  });

  /// Looks now, then from time to time as long as a message waits.
  void look() => _lookIn(Duration.zero);

  void _lookIn(Duration wait) {
    _timer?.cancel();
    if (isClosing() || deliveries.unanswered.isEmpty) return;
    _timer = Timer(wait, () async {
      _timer = null;
      try {
        await _sendToNewRelays();
      } finally {
        if (_timer == null) _lookIn(every);
      }
    });
  }

  Future<void> _sendToNewRelays() async {
    final unanswered = deliveries.unanswered;
    final recipients = {
      for (final (messageId: _, :recipient, wrapId: _) in unanswered) recipient,
    };
    // the relays may close before they answer
    final relaysOf = await Future.any([
      find(recipients),
      closed.then((_) => const <String, List<RelayUrl>>{}),
    ]);
    for (final (:messageId, :recipient, :wrapId) in unanswered) {
      if (isClosing()) return;
      final record = await queue.get(wrapId, account: account);
      final key = wrapKeys[wrapId];
      // it arrived, was sent again or was deleted meanwhile
      if (isClosing() || deliveries.wrapOf(messageId, recipient) != wrapId) {
        continue;
      }
      if (record == null || key == null || _hasExpired(record.event)) continue;
      final added = {...?relaysOf[recipient]}..removeAll(record.relays);
      if (added.isEmpty) continue;
      await writing(
        wrapKeys.publish(
          (event: record.event, key: key),
          relaySet: UrlSet.explicit([...added]),
          account: account,
        ),
      );
    }
  }

  /// The queue takes no such event.
  static bool _hasExpired(Nip01Event wrap) {
    final expiration = expirationOf(wrap);
    return expiration != null &&
        expiration * 1000 <= DateTime.now().millisecondsSinceEpoch;
  }

  void cancel() => _timer?.cancel();
}
