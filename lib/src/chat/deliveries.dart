import 'dart:async';
import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:flutter/foundation.dart';

import '../publish_refusals.dart';
import '../storage/local_store.dart';
import 'wrap_keys.dart';

enum DeliveryState {
  /// Queued a moment ago: there is nothing to say yet.
  sending,

  /// The queue still looks for a relay that takes it.
  waiting,

  /// No relay took it, and none is expected to.
  failed,
}

class _Delivery {
  final String wrapId;

  /// Whether it is one of the copies of a note: a single one is enough.
  final bool isCopy;
  DeliveryState state;
  Map<RelayUrl, String?>? answers;
  Timer? patience;

  /// What the queue holds of it, by account.
  final records = <String, QueuedPublish?>{};
  final watches = <StreamSubscription<QueuedPublish?>>[];

  _Delivery(this.wrapId, this.state, {required this.isCopy});

  /// Whether the queue still tries a relay that does not answer.
  bool get isUnanswered => !isCopy && (answers?.containsValue(null) ?? false);

  void stop() {
    patience?.cancel();
    for (final watch in watches) {
      watch.cancel();
    }
  }
}

/// Follows each message the user sent until a relay of each of its recipients
/// takes it, and each note until a data relay takes one of its copies. A note
/// has its data keys for recipients, and its copies for gift wraps.
class Deliveries {
  final LocalStore store;
  final PublishQueue queue;

  /// The identity, whose queue holds the wraps.
  final String account;

  /// [of] changed.
  final void Function() onChanged;

  /// One more message is [unanswered].
  final void Function() onUnanswered;

  /// By message id, then by recipient, who leaves once a relay of theirs took
  /// it. Empty for a message that reached everyone.
  final _deliveries = <String, Map<String, _Delivery>>{};
  var _closed = false;

  /// How long a relay has to take a message, before it is said to wait.
  final Duration patience;

  Deliveries({
    required this.store,
    required this.queue,
    required this.account,
    required this.patience,
    required this.onChanged,
    required this.onUnanswered,
  });

  /// Those the message [messageId] did not reach yet. Empty for one that
  /// reached everyone, and for one this device did not send.
  Map<String, DeliveryState> of(String messageId) => {
    for (final MapEntry(key: recipient, value: delivery)
        in (_deliveries[messageId] ?? const <String, _Delivery>{}).entries)
      recipient: delivery.state,
  };

  /// Whether the message [messageId], which this device sent, reached
  /// everyone.
  bool hasArrived(String messageId) => _deliveries[messageId]?.isEmpty ?? false;

  /// The gift wrap that carries [messageId] to [recipient], null once a relay
  /// took it.
  String? wrapOf(String messageId, String recipient) =>
      _deliveries[messageId]?[recipient]?.wrapId;

  /// What the relays of [recipient] answered to [messageId], see [answersIn].
  /// Null when that is not why it did not reach them.
  Map<RelayUrl, String?>? answersOf(String messageId, String recipient) =>
      _deliveries[messageId]?[recipient]?.answers;

  /// Whether [relay] got [messageId] for [recipient] from the identity, and so
  /// knows who wrote it.
  bool isOpenTo(RelayUrl relay, String messageId, String recipient) =>
      _deliveries[messageId]?[recipient]
          ?.records[WrapKeys.openAccountOf(account)]
          ?.relays
          .contains(relay) ??
      false;

  /// The gift wraps that a relay of their recipient does not answer to.
  List<({String messageId, String recipient, String wrapId})> get unanswered =>
      [
        for (final MapEntry(key: messageId, value: deliveries)
            in _deliveries.entries)
          for (final MapEntry(key: recipient, value: delivery)
              in deliveries.entries)
            if (delivery.isUnanswered)
              (
                messageId: messageId,
                recipient: recipient,
                wrapId: delivery.wrapId,
              ),
      ];

  /// Follows again what was on its way when the app closed, for the messages
  /// that [isKept] knows. Of the notes and of what arrived, only [last] stay.
  Future<void> open({
    required bool Function(String messageId) isKept,
    required bool Function(String messageId) isNote,
    required Set<String> last,
  }) async {
    final saved = await store.readAll(Tables.deliveries);
    final gone = <String>[];
    for (final MapEntry(key: messageId, :value) in saved.entries) {
      final wraps = (jsonDecode(value) as Map).cast<String, String>();
      final areCopies = isNote(messageId);
      if (!isKept(messageId) ||
          ((wraps.isEmpty || areCopies) && !last.contains(messageId))) {
        gone.add(messageId);
        continue;
      }
      _deliveries.putIfAbsent(messageId, () => {});
      wraps.forEach(
        (recipient, wrapId) => _follow(
          messageId,
          recipient,
          _Delivery(wrapId, DeliveryState.waiting, isCopy: areCopies),
        ),
      );
    }
    await store.delete(Tables.deliveries, gone);
  }

  /// The message [messageId] reached everyone by other means.
  Future<void> noteArrival(String messageId) async {
    if (_closed || _deliveries.containsKey(messageId)) return;
    _deliveries[messageId] = {};
    onChanged();
    await _save(messageId);
  }

  /// Follows the gift wraps of [messageId], by recipient, once queued, or the
  /// copies of a note, by data key.
  Future<void> follow(
    String messageId,
    Map<String, String> wraps, {
    bool areCopies = false,
  }) async {
    if (_closed || wraps.isEmpty) return;
    wraps.forEach((recipient, wrapId) {
      final delivery = _Delivery(
        wrapId,
        DeliveryState.sending,
        isCopy: areCopies,
      );
      delivery.patience = Timer(
        patience,
        () => _setState(delivery, DeliveryState.waiting, null),
      );
      _follow(messageId, recipient, delivery);
    });
    await _save(messageId);
  }

  /// Stops following the messages [messageIds], which the user no longer has.
  Future<void> forget(Iterable<String> messageIds) async {
    final followed = messageIds.where(_deliveries.containsKey).toList();
    for (final messageId in followed) {
      for (final delivery in _deliveries.remove(messageId)!.values) {
        delivery.stop();
      }
    }
    await store.delete(Tables.deliveries, followed);
  }

  void _follow(String messageId, String recipient, _Delivery delivery) {
    final deliveries = _deliveries.putIfAbsent(messageId, () => {});
    deliveries[recipient]?.stop();
    deliveries[recipient] = delivery;
    // the relays that know who writes answer under an account of their own,
    // and last, since they also refused the wrap of a stranger
    final accounts = [
      account,
      if (!delivery.isCopy) WrapKeys.openAccountOf(account),
    ];
    for (final account in accounts) {
      delivery.watches.add(
        queue.watch(delivery.wrapId, account: account).listen((record) {
          delivery.records[account] = record;
          if (delivery.records.length < accounts.length) return;
          _onRecords(messageId, recipient, delivery, [
            for (final account in accounts) ?delivery.records[account],
          ]);
        }),
      );
    }
  }

  void _onRecords(
    String messageId,
    String recipient,
    _Delivery delivery,
    List<QueuedPublish> records,
  ) {
    // one relay is enough for the recipient to read it
    if (records.any((record) => record.ackedRelays.isNotEmpty)) {
      return _onArrived(messageId, recipient, delivery);
    }
    final answers = _answersInAll(records);
    final isRefused = answers?.values.nonNulls.isNotEmpty ?? false;
    final isPending = records.any(
      (record) => record.status == QueuedPublishStatus.pending,
    );
    // without a record too: the queue drops those it gave up on long ago
    if (!isPending || isRefused) {
      _setState(delivery, DeliveryState.failed, answers);
    } else if (answers != null || delivery.state != DeliveryState.sending) {
      _setState(delivery, DeliveryState.waiting, answers);
    }
  }

  /// [answersIn] each of [records], the last one that names a relay winning.
  /// Null while a relay may still take one of them.
  static Map<RelayUrl, String?>? _answersInAll(List<QueuedPublish> records) {
    final all = <RelayUrl, String?>{};
    for (final record in records) {
      final answers = answersIn(record);
      if (answers == null) return null;
      all.addAll(answers);
    }
    return all.isEmpty ? null : all;
  }

  void _onArrived(String messageId, String recipient, _Delivery delivery) {
    delivery.stop();
    final deliveries = _deliveries[messageId];
    if (_closed || deliveries?[recipient] != delivery) return;
    deliveries!.remove(recipient);
    if (delivery.isCopy) {
      for (final other in deliveries.values) {
        other.stop();
      }
      deliveries.clear();
    }
    unawaited(_save(messageId));
    onChanged();
  }

  void _setState(
    _Delivery delivery,
    DeliveryState state,
    Map<RelayUrl, String?>? answers,
  ) {
    if (_closed ||
        delivery.state == state && mapEquals(delivery.answers, answers)) {
      return;
    }
    final wasUnanswered = delivery.isUnanswered;
    delivery
      ..state = state
      ..answers = answers;
    delivery.patience?.cancel();
    onChanged();
    if (delivery.isUnanswered && !wasUnanswered) onUnanswered();
  }

  Future<void> _save(String messageId) {
    final deliveries = _deliveries[messageId];
    if (deliveries == null) return store.delete(Tables.deliveries, [messageId]);
    return store.write(Tables.deliveries, {
      messageId: jsonEncode({
        for (final MapEntry(key: recipient, value: delivery)
            in deliveries.entries)
          recipient: delivery.wrapId,
      }),
    });
  }

  void close() {
    _closed = true;
    for (final deliveries in _deliveries.values) {
      for (final delivery in deliveries.values) {
        delivery.stop();
      }
    }
  }
}
