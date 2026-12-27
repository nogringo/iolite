import 'dart:async';
import 'dart:math';

import 'package:dostr_core/dostr_core.dart';

typedef RelayOutcomes = Map<RelayUrl, RelayRequestOutcome>;

/// The events of one filter that come on a few relays while it is open. A
/// relay that is out of reach is tried until it answers.
class RelayWatch {
  final RelayManager relayManager;
  final RelayReqs reqs;
  final List<RelayUrl> relays;
  final Filter filter;
  final AuthPolicy auth;

  /// Each event may come several times.
  final void Function(Nip01Event event) onEvent;

  /// Where the subscription of a relay stands. It is caught up the first time,
  /// and each time its connection comes back.
  final void Function(RelayUrl relay, RelayOutcomes outcomes)? onOutcomes;

  /// Whether a relay answers, each time it is tried.
  final void Function(RelayUrl relay, bool answers)? onTried;

  RelayWatch({
    required this.relayManager,
    required this.reqs,
    required this.relays,
    required this.filter,
    required this.auth,
    required this.onEvent,
    this.onOutcomes,
    this.onTried,
  });

  final _live = <RelayUrl, RelayReq>{};

  /// The relays that are not listened to, until they can be reached.
  final _lost = <RelayUrl, Timer>{};
  final _attempts = <RelayUrl, int>{};
  var _closed = false;

  void open() => relays.forEach(_listenTo);

  void _listenTo(RelayUrl relay) {
    final req = _live[relay] = reqs.req(
      relays: {
        relay: [filter.clone()],
      },
      closeOnEose: false,
      auth: auth,
    );
    req.events.listen((received) => onEvent(received.event));
    req.outcomesStream.listen((outcomes) {
      if (_closed) return;
      final status = outcomes[relay]?.status;
      if (status == RelayRequestStatus.eose) _attempts.remove(relay);
      if (status == RelayRequestStatus.eose ||
          status == RelayRequestStatus.closed) {
        onTried?.call(relay, true);
      }
      onOutcomes?.call(relay, outcomes);
    });
    unawaited(
      req.done.then((outcomes) {
        if (_closed) return;
        switch (outcomes[relay]?.status) {
          case RelayRequestStatus.notSent || RelayRequestStatus.disconnected:
            _listenLater(relay);
          default:
          // it refused, and would again
        }
      }),
    );
  }

  void _listenLater(RelayUrl relay) {
    final attempts = _attempts.update(relay, (n) => n + 1, ifAbsent: () => 0);
    _lost[relay] = Timer(
      Duration(seconds: 2 << min(attempts, 5)),
      () => _reach(relay),
    );
  }

  Future<void> _reach(RelayUrl relay) async {
    _lost.remove(relay)?.cancel();
    // a REQ alone leaves a relay that just failed alone for a minute
    final (:connected, failure: _) = await relayManager.connectRelay(relay);
    if (_closed) return;
    onTried?.call(relay, connected);
    connected ? _listenTo(relay) : _listenLater(relay);
  }

  /// Tries now the relays that were out of reach.
  void retryNow() {
    _attempts.clear();
    _lost.keys.toList().forEach(_reach);
  }

  Future<void> close() async {
    _closed = true;
    for (final retry in _lost.values) {
      retry.cancel();
    }
    await Future.wait(_live.values.map((req) => req.close()));
  }
}
