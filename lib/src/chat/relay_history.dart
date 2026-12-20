import 'dart:async';
import 'dart:math';

import 'package:dostr_core/dostr_core.dart';

import 'chat_store.dart';

typedef RelayOutcomes = Map<RelayUrl, RelayRequestOutcome>;

/// The events of one filter on a few relays: those that come while it is
/// open, and those already there, read page after page since a relay serves
/// only so many at once.
///
/// What a relay gave is not asked again at the next launch, but for the last
/// [_overlap]. One that is out of reach is tried until it answers.
class RelayHistory {
  final RelayManager relayManager;
  final RelayReqs reqs;
  final ChatStore store;

  /// Whose events these are, to tell what was read for one key from another.
  final String lane;
  final List<RelayUrl> relays;
  final Filter filter;
  final AuthPolicy auth;

  /// Completes once the event is dealt with. One may come several times.
  final Future<void> Function(Nip01Event event) onEvent;

  /// Where the subscription to the new events stands.
  final void Function(RelayOutcomes outcomes) onOutcomes;

  /// Every relay that answers gave what it holds.
  final void Function()? onRead;

  /// How many events a relay is asked for at once.
  final int pageSize;

  RelayHistory({
    required this.relayManager,
    required this.reqs,
    required this.store,
    required this.lane,
    required this.relays,
    required this.filter,
    required this.auth,
    required this.onEvent,
    required this.onOutcomes,
    this.onRead,
    this.pageSize = 500,
  });

  /// An event is older than the day it reaches its relay: a gift wrap is dated
  /// up to two days back, and the device that wrote it may have been offline.
  static const _overlap = 30 * 24 * 60 * 60;

  /// For what was offline for longer than that.
  static const _readWholeEvery = 30 * 24 * 60 * 60;

  final _live = <RelayUrl, RelayReq>{};

  /// The relays that are not listened to, until they can be reached.
  final _lost = <RelayUrl, Timer>{};
  final _attempts = <RelayUrl, int>{};
  final _pages = <RelayReq>{};
  final _caughtUp = <RelayUrl>{};
  final _reading = <RelayUrl>{};

  /// The relays to read again, whose connection dropped meanwhile.
  final _missed = <RelayUrl>{};
  final _failures = <RelayUrl, int>{};
  final _retries = <RelayUrl, Timer>{};
  var _closed = false;

  void open() => relays.forEach(_listenTo);

  void _listenTo(RelayUrl relay) {
    final req = _live[relay] = reqs.req(
      // the pages give the rest. No `since`: what is new to the relay may
      // have any date
      relays: {
        relay: [filter.clone()..limit = 1],
      },
      closeOnEose: false,
      auth: auth,
    );
    req.events.listen((received) => onEvent(received.event));
    req.outcomesStream.listen((outcomes) {
      if (_closed) return;
      if (outcomes[relay]?.status != RelayRequestStatus.eose) {
        _caughtUp.remove(relay);
      } else if (_caughtUp.add(relay)) {
        _attempts.remove(relay);
        // the first time, and each time its connection comes back
        _read(relay);
      }
      onOutcomes(outcomes);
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
    connected ? _listenTo(relay) : _listenLater(relay);
  }

  /// Tries now the relays that were out of reach.
  void retryNow() {
    _attempts.clear();
    _lost.keys.toList().forEach(_reach);
  }

  Future<void> _read(RelayUrl relay) async {
    _retries.remove(relay)?.cancel();
    if (!_reading.add(relay)) {
      _missed.add(relay);
      return;
    }
    final start = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final last = await store.readUpTo(lane, relay);
    final whole = last == null || start - last.wholeAt > _readWholeEvery;
    final isRead = await _readPages(
      relay,
      since: whole ? null : last.at - _overlap,
    );
    if (_closed) return;
    if (isRead) {
      await store.putReadUpTo(
        lane,
        relay,
        at: start,
        wholeAt: whole ? start : last.wholeAt,
      );
    }
    _reading.remove(relay);
    if (_closed) return;
    if (_missed.remove(relay)) return _read(relay);
    if (!isRead) return _readLater(relay);
    _failures.remove(relay);
    if (_reading.isEmpty) onRead?.call();
  }

  /// For a relay that is there and did not give a page. One that left is read
  /// when it comes back.
  void _readLater(RelayUrl relay) {
    if (!_caughtUp.contains(relay)) return;
    final failures = _failures.update(relay, (n) => n + 1, ifAbsent: () => 0);
    _retries[relay] = Timer(
      Duration(minutes: 1 << min(failures, 5)),
      () => _read(relay),
    );
  }

  /// Reads back in time, and says whether [relay] gave everything.
  Future<bool> _readPages(RelayUrl relay, {int? since}) async {
    int? until;
    while (!_closed) {
      final page = await _readPage(relay, since: since, until: until);
      if (page == null) return false;
      if (page.isEmpty) return true;
      await Future.wait(page.map(onEvent));
      final oldest = page.map((event) => event.createdAt).reduce(min);
      // the next page starts in the second where this one was cut
      until = oldest == until ? oldest - 1 : oldest;
    }
    return false;
  }

  Future<List<Nip01Event>?> _readPage(
    RelayUrl relay, {
    int? since,
    int? until,
  }) async {
    final req = reqs.req(
      relays: {
        relay: [
          filter.clone()
            ..since = since
            ..until = until
            ..limit = pageSize,
        ],
      },
      auth: auth,
      timeout: const Duration(seconds: 30),
    );
    _pages.add(req);
    final events = [
      await for (final received in req.events)
        // a relay that ignores `until` would give the same page for ever
        if (until == null || received.event.createdAt <= until) received.event,
    ];
    final outcome = (await req.done)[relay];
    _pages.remove(req);
    return outcome?.status == RelayRequestStatus.eose ? events : null;
  }

  Future<void> close() async {
    _closed = true;
    for (final retry in [..._retries.values, ..._lost.values]) {
      retry.cancel();
    }
    await Future.wait([..._live.values, ..._pages].map((req) => req.close()));
  }
}
