import 'dart:async';
import 'dart:convert';

import 'package:dostr_publish_queue/dostr_publish_queue.dart';

import '../storage/local_store.dart';

enum DeliveryState {
  /// Queued a moment ago: there is nothing to say yet.
  sending,

  /// The queue still looks for a relay that takes it.
  waiting,

  /// No relay took it, and the queue gave up.
  failed,
}

class _Delivery {
  final String wrapId;
  DeliveryState state;
  Timer? patience;
  StreamSubscription<QueuedPublish?>? watch;

  _Delivery(this.wrapId, this.state);

  void stop() {
    patience?.cancel();
    watch?.cancel();
  }
}

/// Follows each message the user sent until a relay of each of its recipients
/// takes it.
class Deliveries {
  final LocalStore store;
  final PublishQueue queue;

  /// The identity, whose queue holds the wraps.
  final String account;

  /// [of] changed.
  final void Function() onChanged;

  /// By message id, then by recipient. One that arrived is not kept.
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
  });

  /// Those the message [messageId] did not reach yet. Empty for one that
  /// reached everyone, and for one this device did not send.
  Map<String, DeliveryState> of(String messageId) => {
    for (final MapEntry(key: recipient, value: delivery)
        in (_deliveries[messageId] ?? const <String, _Delivery>{}).entries)
      recipient: delivery.state,
  };

  /// The gift wrap that carries [messageId] to [recipient], null once a relay
  /// took it.
  String? wrapOf(String messageId, String recipient) =>
      _deliveries[messageId]?[recipient]?.wrapId;

  /// Follows again what was on its way when the app closed, for the messages
  /// that [isKept] knows.
  Future<void> open({required bool Function(String messageId) isKept}) async {
    final saved = await store.readAll(Tables.deliveries);
    for (final MapEntry(key: messageId, :value) in saved.entries) {
      if (!isKept(messageId)) continue;
      (jsonDecode(value) as Map).cast<String, String>().forEach(
        (recipient, wrapId) => _follow(
          messageId,
          recipient,
          _Delivery(wrapId, DeliveryState.waiting),
        ),
      );
    }
    await store.delete(
      Tables.deliveries,
      saved.keys.where((messageId) => !isKept(messageId)).toList(),
    );
  }

  /// Follows the gift wraps of [messageId], by recipient, once queued.
  Future<void> follow(String messageId, Map<String, String> wraps) async {
    if (_closed || wraps.isEmpty) return;
    wraps.forEach((recipient, wrapId) {
      final delivery = _Delivery(wrapId, DeliveryState.sending);
      delivery.patience = Timer(
        patience,
        () => _setState(delivery, DeliveryState.waiting),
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
    delivery.watch = queue.watch(delivery.wrapId, account: account).listen((
      record,
    ) {
      // one relay is enough for the recipient to read it
      if (record != null && record.ackedRelays.isNotEmpty) {
        return _onArrived(messageId, recipient, delivery);
      }
      switch (record?.status) {
        case QueuedPublishStatus.pending:
          if (delivery.state == DeliveryState.failed) {
            _setState(delivery, DeliveryState.waiting);
          }
        // without a record too: the queue drops those it gave up on long ago
        default:
          _setState(delivery, DeliveryState.failed);
      }
    });
  }

  void _onArrived(String messageId, String recipient, _Delivery delivery) {
    delivery.stop();
    final deliveries = _deliveries[messageId];
    if (_closed || deliveries?[recipient] != delivery) return;
    deliveries!.remove(recipient);
    if (deliveries.isEmpty) _deliveries.remove(messageId);
    unawaited(_save(messageId));
    onChanged();
  }

  void _setState(_Delivery delivery, DeliveryState state) {
    if (_closed || delivery.state == state) return;
    delivery.state = state;
    if (state == DeliveryState.failed) delivery.patience?.cancel();
    onChanged();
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
