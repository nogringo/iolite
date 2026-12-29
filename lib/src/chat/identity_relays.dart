import 'dart:async';
import 'dart:math';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'package:flutter/foundation.dart' show listEquals;

import 'chat_store.dart';

/// Where the identity receives its messages (kind 10050), and the relays it
/// lists (kind 10002): as this device last read them, then as the relays have
/// them. It publishes the first list, and sees that the relays it names have
/// it.
class IdentityRelays {
  final NostrSigner identity;
  final ChatStore store;
  final RelayReqs reqs;
  final PublishQueue queue;
  final DmRelaysFetcher fetcher;

  /// Completes when the session ends.
  final Future<void> closed;
  final bool Function() isClosing;

  /// Has the session wait for what is on its way to the store.
  final Future<void> Function(Future<void> write) writing;

  /// The relays answered, or none did. [isChanged] when [wrapRelays] is no
  /// longer what it was.
  final void Function({required bool isChanged}) onLookedUp;

  List<RelayUrl> _messageRelays = [];

  /// The kind 10050 [messageRelays] comes from.
  Nip01Event? _messageRelayList;

  /// Those of the relay list of the identity (kind 10002). Other clients sent
  /// messages there, without a kind 10050 to go by, so they are read too.
  /// Nothing announces them, and what they refuse is not shown.
  List<RelayUrl> _listedRelays = [];

  /// The kind 10002 [_listedRelays] comes from.
  Nip01Event? _relayList;

  /// The last one its relays were asked for, see [register].
  String? _registered;
  Future<void> _announcing = Future.value();
  Timer? _lookupTimer;
  var _lookupFailures = 0;
  var _lookingUp = false;

  /// False once relays answered that the identity has no kind 10050, or gave
  /// one that names no relay.
  bool hasList = true;

  /// Whether relays answered that the identity has no kind 10050 at all.
  var _isMissing = false;

  /// Completes once a relay answered [lookUp].
  final _answered = Completer<void>();

  /// Whether [publishMissing] is still to say if there is a list.
  bool get isSettling => _isSettling;
  var _isSettling = false;

  IdentityRelays({
    required this.identity,
    required this.store,
    required this.reqs,
    required this.queue,
    required this.fetcher,
    required this.closed,
    required this.isClosing,
    required this.writing,
    required this.onLookedUp,
  });

  String get _me => identity.publicKey;

  int get _listedAt => _messageRelayList?.createdAt ?? 0;

  /// Where others send the identity its messages.
  List<RelayUrl> get messageRelays => _messageRelays;

  /// Where the gift wraps of the identity are read and deleted.
  List<RelayUrl> get wrapRelays =>
      {..._messageRelays, ..._listedRelays}.toList();

  /// Ends once the list that was published last went as far as it goes.
  Future<void> get announcing => _announcing;

  /// Takes the lists of the last launch out of the store.
  Future<void> open() async {
    final relays = await store.messageRelays();
    if (relays != null) _useMessageRelays(relays);
    final relayList = await store.relayList();
    if (relayList != null) _useRelayList(relayList);
  }

  /// Where the identity receives its messages, as [event] says it.
  void _useMessageRelays(Nip01Event event) {
    _messageRelays = dmRelaysOf(event);
    _messageRelayList = event;
    hasList = _messageRelays.isNotEmpty;
    _isMissing = false;
  }

  void _useRelayList(Nip01Event event) {
    _listedRelays = allRelaysOf(event);
    _relayList = event;
  }

  /// Keeps [event], the kind 10002 of the identity, when it is newer.
  Future<void> _keepRelayList(Nip01Event event) async {
    if (event.createdAt <= (_relayList?.createdAt ?? 0)) return;
    _useRelayList(event);
    await writing(store.putRelayList(event));
  }

  /// Takes [event], a kind 10002 of the identity that was just published.
  /// Whether [wrapRelays] changed.
  Future<bool> useRelayList(Nip01Event event) async {
    final before = wrapRelays;
    await _keepRelayList(event);
    return !listEquals(before, wrapRelays);
  }

  Future<EventLookup> _lookUpRelayList() async {
    final nip65 = fetcher.nip65Fetcher;
    if (nip65 == null) return const EventNotFound();
    try {
      return await nip65.lookup(_me);
    } on StateError catch (e) {
      return EventUnavailable('$e');
    }
  }

  /// Asks where the identity receives its messages and which relays it lists,
  /// until a relay answers.
  Future<void> lookUp() async {
    _lookupTimer?.cancel();
    _lookupTimer = null;
    if (_lookingUp || isClosing()) return;
    _lookingUp = true;
    // the lookup of the kind 10050 needs this one anyway
    final relayListLookup = _lookUpRelayList();
    final EventLookup lookup;
    final EventLookup relayList;
    try {
      lookup = await fetcher.lookup(_me);
    } on StateError {
      // the relays are closed before the answer came
      if (isClosing()) return;
      rethrow;
    } finally {
      relayList = await relayListLookup;
      _lookingUp = false;
    }
    if (isClosing()) return;
    final before = wrapRelays;
    if (relayList case EventFound(:final event)) {
      await _keepRelayList(event);
      if (isClosing()) return;
    }
    switch (lookup) {
      case EventFound(:final event) when event.createdAt > _listedAt:
        _useMessageRelays(event);
        await writing(store.putMessageRelays(event));
        if (isClosing()) return;
      case EventFound(:final event) when event.createdAt < _listedAt:
        // the app closed before the last list went further than its relays
        unawaited(_announce(_messageRelayList!));
      case EventFound() || EventUnavailable():
        break;
      case EventNotFound():
        if (_messageRelayList case final known?) {
          // they lost it, or those that have it are silent
          unawaited(_announce(known));
        } else {
          hasList = false;
          _isMissing = true;
        }
    }
    if (lookup is! EventUnavailable && !_answered.isCompleted) {
      _answered.complete();
    }
    if (lookup is EventUnavailable || relayList is EventUnavailable) {
      final wait = Duration(seconds: 2 << min(_lookupFailures++, 5));
      _lookupTimer = Timer(wait, lookUp);
    }
    onLookedUp(isChanged: !listEquals(before, wrapRelays));
  }

  /// Asks again now when no relay answered yet: the network may be back.
  void lookUpIfWaiting() {
    if (_lookupTimer != null) unawaited(lookUp());
  }

  /// The same, and the next tries come soon again.
  void retryNow() {
    _lookupFailures = 0;
    lookUpIfWaiting();
  }

  /// Reads the kind 10050 again on each relay that should have it: [lookUp]
  /// takes the answer of one. Whether they all answered.
  Future<bool> _lookAgain() async {
    final nip65 = fetcher.nip65Fetcher;
    if (nip65 == null) return true;
    final answers =
        await EventFetcher(
              reqs: reqs,
              urlLists: fetcherUrlListWatchFn(nip65: nip65, dmRelays: fetcher),
              name: 'own-dm-relays',
            )
            .fetch(
              Filter(kinds: [10050], authors: [_me], limit: 1),
              from: _home,
            )
            .done;
    for (final event in answers.events) {
      if (isClosing()) break;
      // a relay may send events that do not match the filter
      if (event.kind != 10050 || event.pubkey != _me) continue;
      if (event.createdAt <= _listedAt) continue;
      _useMessageRelays(event);
      await fetcher.cache?.save(event);
      await writing(store.putMessageRelays(event));
    }
    return answers.complete;
  }

  /// Where the lists of the identity are looked for: its write relays, or the
  /// indexers when it has no relay list.
  UrlSet get _home =>
      UrlSet.fallback([UrlSet.outbox(_me), UrlSet.explicit(fetcher.relays)]);

  /// Publishes [urls] when the identity never said where it receives its
  /// messages. A relay that does not answer may have a list, which this one
  /// would replace: nothing is published then, unless [despiteSilence].
  ///
  /// Whether the list changed.
  Future<bool> publishMissing(
    List<String> urls, {
    bool despiteSilence = false,
  }) async {
    _isSettling = true;
    try {
      await Future.any([_answered.future, closed]);
      if (isClosing() || !_isMissing) return false;
      final allAnswered = await _lookAgain();
      if (_isMissing && (allAnswered || despiteSilence)) await publish(urls);
      return !_isMissing;
    } on StateError {
      // the relays are closed before the answer came
      if (isClosing()) return false;
      rethrow;
    } finally {
      _isSettling = false;
    }
  }

  /// Publishes [urls] for a user who asked to receive messages, unless a relay
  /// has a list of theirs after all. Whether the list changed.
  Future<bool> publishIfNone(List<String> urls) async {
    final before = _messageRelayList;
    await _lookAgain();
    if (!hasList) await publish(urls);
    return !identical(before, _messageRelayList);
  }

  /// Publishes the identity's kind 10050, the relays where others send it
  /// messages. One identity signature.
  Future<void> publish(List<String> urls) async {
    if (isClosing()) return;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final event = await identity.sign(
      Nip01Event(
        pubkey: _me,
        kind: 10050,
        tags: [
          for (final url in urls) ['relay', url],
        ],
        content: '',
        // a relay keeps the newer of two versions
        createdAt: max(now, _listedAt + 1),
      ),
    );
    if (isClosing()) return;
    await writing(store.putMessageRelays(event));
    await fetcher.cache?.save(event);
    _useMessageRelays(event);
    _registered = event.id;
    await _announce(event);
  }

  /// Sends [list], a kind 10050, to the relays it names, then where senders
  /// look for it. In the other order, a sender could read it first, and have
  /// their message refused by a relay that does not know of it yet.
  Future<void> _announce(Nip01Event list) async {
    final named = UrlSet.explicit(dmRelaysOf(list));
    await queue.publish(list, relaySet: named, account: _me);
    _announcing = _announceFurther(list, named);
  }

  Future<void> _announceFurther(Nip01Event list, UrlSet named) async {
    await Future.any([
      queue
          .watch(list.id, account: _me)
          .firstWhere(_triedEverywhere, orElse: () => null),
      closed,
    ]);
    await queue.publish(
      list,
      relaySet: UrlSet.union([named, _home]),
      account: _me,
    );
  }

  /// Whether each relay of [entry] took it, refused it or failed once. The
  /// queue counts no attempt for a relay it already knows to be out of reach.
  static bool _triedEverywhere(QueuedPublish? entry) =>
      entry?.status != QueuedPublishStatus.pending ||
      entry!.remainingRelays.every(entry.lastErrors.containsKey);

  /// Gives the kind 10050 to the relays it names that do not have it: one may
  /// take messages only for who has a list there (docs/services.md).
  Future<void> register() async {
    final list = _messageRelayList;
    if (list == null || list.id == _registered) return;
    _registered = list.id;
    await Future.wait([
      for (final relay in dmRelaysOf(list))
        _lacks(relay, list).then((lacks) async {
          if (!lacks || isClosing()) return;
          await queue.republish(list.id, relay: relay, account: _me) ??
              await queue.publish(
                list,
                relaySet: UrlSet.explicit([relay]),
                account: _me,
              );
        }),
    ]);
  }

  Future<bool> _lacks(RelayUrl relay, Nip01Event list) async {
    final req = reqs.req(
      relays: {
        relay: [
          Filter(kinds: [list.kind], authors: [_me], limit: 1),
        ],
      },
      auth: AuthPolicy.allow(identity),
      timeout: const Duration(seconds: 10),
    );
    await for (final received in req.events) {
      if (received.event.createdAt >= list.createdAt) return false;
    }
    return (await req.done)[relay]?.status == RelayRequestStatus.eose;
  }

  void cancel() => _lookupTimer?.cancel();
}
