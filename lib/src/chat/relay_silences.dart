import 'package:dostr_core/dostr_core.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import '../link_previews.dart';
import 'chat_store.dart';

/// Whether any device can reach [relay]: not one of a private network or of
/// Tor, nor one without TLS from a browser, which refuses it.
bool isPublicRelay(RelayUrl relay) {
  if (kIsWeb && relay.startsWith('ws:')) return false;
  final url = Uri.parse(relay.replaceFirst('ws', 'http'));
  return isOnTheInternet(url) && !url.host.endsWith('.onion');
}

/// Tells the relays that are gone from those that are out of reach for a
/// while: some run at home, and come back.
class RelaySilences {
  final ChatStore store;

  /// How long a relay does not answer before it counts as gone.
  final Duration patience;

  /// The same when no relay of its list answers.
  final Duration patienceForAll;

  /// What [goneAmong] gives may have changed.
  final void Function() onChanged;

  /// When each relay first failed since it last answered, in milliseconds.
  /// The time of that answer would not do: a relay that fails once after the
  /// app was closed for a week would count as gone.
  final _since = <RelayUrl, int>{};

  /// How long each one had been silent when it last failed. Empty when iolite
  /// starts: a relay may have come back meanwhile.
  final _silentFor = <RelayUrl, Duration>{};

  RelaySilences({
    required this.store,
    required this.patience,
    required this.patienceForAll,
    required this.onChanged,
  });

  Future<void> open() async => _since.addAll(await store.silentRelays());

  Set<RelayUrl> goneAmong(List<RelayUrl> relays) {
    Set<RelayUrl> silentFor(Duration time) => {
      for (final relay in relays)
        if (_silentFor[relay] case final silence? when silence >= time) relay,
    };
    final silent = silentFor(patienceForAll);
    return relays.every(silent.contains) ? silent : silentFor(patience);
  }

  Future<void> noteAnswer(RelayUrl relay) async {
    if (_silentFor.remove(relay) != null) onChanged();
    if (_since.remove(relay) != null) await store.putSilentRelays(_since);
  }

  /// To call only when the network is there, or every relay would seem gone.
  Future<void> noteFailure(RelayUrl relay) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final isFirst = !_since.containsKey(relay);
    final silence = Duration(
      milliseconds: now - _since.putIfAbsent(relay, () => now),
    );
    final before = _silentFor[relay];
    _silentFor[relay] = silence;
    final isLonger = [
      patience,
      patienceForAll,
    ].any((time) => silence >= time && (before == null || before < time));
    if (isLonger) onChanged();
    if (isFirst) await store.putSilentRelays(_since);
  }
}
