import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'package:flutter/foundation.dart' show listEquals;

import '../chat/relay_watch.dart';
import '../deletions.dart';
import '../self_list.dart';
import '../storage/local_store.dart';

/// NIP-65.
const kRelayListKind = 10002;

typedef _Answer = ({Nip01Event? list, RelayRequestOutcome outcome});

/// Where each data key keeps its data: a relay list of its own (NIP-65), which
/// it signs.
///
/// Anyone may read these lists, which do not name the identity.
class DataRelayLists {
  final LocalStore store;
  final RelayManager relayManager;
  final RelayReqs reqs;
  final PublishQueue queue;

  /// The identity, whose queue holds the lists.
  final String account;

  /// Where every device looks for the lists, whatever relays they name.
  final List<RelayUrl> homes;

  /// The signer of a data key, null when this device does not reach it.
  final NostrSigner? Function(String dataPubkey) signerOf;

  /// Another device changed a list.
  final void Function() onChanged;

  final _lists = <String, Nip01Event>{};

  /// Where [send] has yet to publish the lists that [write] signed, by key.
  final _unsent = <String, Set<RelayUrl>>{};
  final _watches = <String, RelayWatch>{};
  var _closed = false;

  static final _random = Random.secure();
  static const _prefix = 'list:';

  DataRelayLists({
    required this.store,
    required this.relayManager,
    required this.reqs,
    required this.queue,
    required this.account,
    required this.homes,
    required this.signerOf,
    required this.onChanged,
  });

  Future<void> open() async {
    for (final MapEntry(:key, :value) in (await store.readAll(
      Tables.privateRelays,
    )).entries) {
      if (!key.startsWith(_prefix)) continue;
      _lists[key.substring(_prefix.length)] = Nip01Event.fromJson(
        jsonDecode(value) as Map,
      );
    }
  }

  /// Where [dataPubkey] keeps its data, null while its list is not known.
  List<RelayUrl>? relaysOf(String dataPubkey) => switch (_lists[dataPubkey]) {
    final list? => writeRelaysOf(list),
    null => null,
  };

  /// The relays that some list names, for anyone to read.
  Set<RelayUrl> get named => {
    for (final list in _lists.values) ...writeRelaysOf(list),
  };

  /// What a deletion of the list of [dataPubkey] names.
  List<DeletionTarget> targetsOfList(String dataPubkey) =>
      switch (_lists[dataPubkey]) {
        final list? => targetsOf(list),
        null => const [],
      };

  /// Asks [homes] for the list of [dataPubkey], and sends it again to those
  /// that lost it. It is only missing once each of them said so: a new one
  /// would replace the one that a silent home holds.
  Future<SelfListState<List<RelayUrl>>> refresh(String dataPubkey) async {
    final answers = Map.fromIterables(
      homes,
      await Future.wait(homes.map((home) => _ask(home, dataPubkey))),
    );
    for (final (:list, outcome: _) in answers.values) {
      if (list != null && _isNews(list)) await _keep(list);
    }
    final silent = {
      for (final MapEntry(key: home, value: answer) in answers.entries)
        if (answer.outcome.status != RelayRequestStatus.eose)
          home: answer.outcome,
    };
    final current = _lists[dataPubkey];
    if (current == null) {
      return silent.isEmpty
          ? const SelfListMissing()
          : SelfListUnknown(
              SelfListProblem.relaysNotRead,
              [
                for (final MapEntry(key: home, value: outcome)
                    in silent.entries)
                  '$home: $outcome',
              ].join(', '),
            );
    }
    for (final MapEntry(key: home, value: answer) in answers.entries) {
      final isCurrent = answer.list?.id == current.id;
      if (!isCurrent && !silent.containsKey(home) && !_closed) {
        await _sendAgain(current, home);
      }
    }
    return SelfListFound(writeRelaysOf(current));
  }

  Future<_Answer> _ask(RelayUrl home, String dataPubkey) async {
    final req = reqs.req(
      relays: {
        home: [_filterOf(dataPubkey)],
      },
      auth: _authOf(dataPubkey),
      timeout: const Duration(seconds: 5),
      name: 'data-relays',
    );
    Nip01Event? newest;
    await for (final RelayReqEvent(:event) in req.events) {
      if (newest == null || _isNewer(event, newest)) newest = event;
    }
    return (
      list: newest,
      outcome:
          (await req.done)[home] ??
          const RelayRequestOutcome(RelayRequestStatus.notSent),
    );
  }

  static Filter _filterOf(String dataPubkey) =>
      Filter(kinds: [kRelayListKind], authors: [dataPubkey]);

  AuthPolicy _authOf(String dataPubkey) => switch (signerOf(dataPubkey)) {
    final signer? => AuthPolicy.allow(signer),
    null => const AuthPolicy.never(),
  };

  Future<void> _sendAgain(Nip01Event list, RelayUrl home) async {
    final record = await queue.get(list.id, account: account);
    if (record?.terminalErrors.containsKey(home) ?? false) return;
    final wasTaken = record?.ackedRelays.contains(home) ?? false;
    // the queue never asks again a relay that took it
    if (wasTaken) await queue.remove(list.id, account: account);
    await queue.publish(
      list,
      relaySet: UrlSet.explicit(
        {home, if (wasTaken) ...record!.remainingRelays}.toList(),
      ),
      account: account,
    );
  }

  /// Has [dataKey] sign a list that names [relays], unless its own does. It
  /// goes out with [send].
  Future<void> write(NostrSigner dataKey, List<RelayUrl> relays) async {
    final pubkey = dataKey.publicKey;
    final before = _lists[pubkey];
    final left = relaysOf(pubkey);
    if (listEquals(left, relays)) return;
    final list = await dataKey.sign(
      Nip01Event(
        pubkey: pubkey,
        kind: kRelayListKind,
        tags: [
          for (final relay in relays) ['r', relay],
          for (final tag in before?.tags ?? const <List<String>>[])
            if (tag.firstOrNull != 'r') tag,
        ],
        content: before?.content ?? '',
        createdAt: _dateAfter(before),
      ),
    );
    _unsent.putIfAbsent(pubkey, () => {}).addAll([...?left, ...relays]);
    await _keep(list);
  }

  /// A random time of the last two days: the identity may sign something at
  /// the same second, which would tell whose key it is.
  static int _dateAfter(Nip01Event? before) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final from = max(
      now - const Duration(days: 2).inSeconds,
      // a relay keeps the newer of two versions
      (before?.createdAt ?? 0) + 1,
    );
    return from >= now ? from : from + _random.nextInt(now - from + 1);
  }

  /// Publishes the lists that [write] signed: to [homes], to the relays they
  /// name, and to those they leave.
  Future<void> send() async {
    final unsent = Map.of(_unsent);
    _unsent.clear();
    for (final MapEntry(key: pubkey, value: relays) in unsent.entries) {
      final list = _lists[pubkey];
      if (list == null) continue;
      await queue.publish(
        list,
        relaySet: UrlSet.explicit({...homes, ...relays}.toList()),
        account: account,
      );
    }
  }

  Future<void> forget(String dataPubkey) async {
    _lists.remove(dataPubkey);
    _unsent.remove(dataPubkey);
    await store.delete(Tables.privateRelays, ['$_prefix$dataPubkey']);
  }

  /// Hears of the versions that other devices publish of the lists of
  /// [dataPubkeys], and of no other list.
  void follow(Set<String> dataPubkeys) {
    if (_closed) return;
    _watches.removeWhere((pubkey, watch) {
      if (dataPubkeys.contains(pubkey)) return false;
      unawaited(watch.close());
      return true;
    });
    for (final pubkey in dataPubkeys) {
      // one each: a filter with two keys would tell that they go together
      _watches.putIfAbsent(
        pubkey,
        () => RelayWatch(
          relayManager: relayManager,
          reqs: reqs,
          relays: homes,
          filter: _filterOf(pubkey),
          auth: _authOf(pubkey),
          onEvent: _hearOf,
        )..open(),
      );
    }
  }

  void retryNow() {
    for (final watch in _watches.values) {
      watch.retryNow();
    }
  }

  Future<void> _hearOf(Nip01Event list) async {
    if (_closed || !_isNews(list)) return;
    await _keep(list);
    if (!_closed) onChanged();
  }

  bool _isNews(Nip01Event list) => switch (_lists[list.pubkey]) {
    final known? => _isNewer(list, known),
    null => true,
  };

  /// NIP-01: of two versions of the same second, relays keep the lowest id.
  static bool _isNewer(Nip01Event list, Nip01Event other) =>
      list.createdAt > other.createdAt ||
      list.createdAt == other.createdAt && list.id.compareTo(other.id) < 0;

  Future<void> _keep(Nip01Event list) async {
    if (_closed) return;
    _lists[list.pubkey] = list;
    await store.write(Tables.privateRelays, {
      '$_prefix${list.pubkey}': list.toJsonString(),
    });
  }

  Future<void> close() async {
    _closed = true;
    await Future.wait([for (final watch in _watches.values) watch.close()]);
  }
}
