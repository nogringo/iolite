import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dostr_core/dostr_core.dart';

import '../data_keys/data_deletions.dart';
import '../data_keys/data_events.dart';
import '../data_keys/data_outbox.dart';
import 'chat_store.dart';
import 'models.dart';

/// What the user set for themselves, by name: the read markers, the drafts,
/// what they chose for each conversation, the accounts they blocked. The data
/// keys keep one version of each (NIP-78), and the latest one wins on every
/// device, but for the read markers: the one that covers more does.
class DataState {
  final ChatStore store;
  final DataOutbox outbox;
  final DataDeletions deletions;

  /// The data keys this device writes with.
  final List<NostrSigner> Function() keys;

  /// Sends what a data key signed to the data relays.
  final Future<void> Function(Nip01Event event) publish;

  /// How long a change waits for the next ones before they go out together.
  final Duration wait;

  /// The user changed [name] on this device.
  final void Function(String name) onSet;

  /// Another device changed [name], which held [before] here, to [content].
  /// Called before it takes its place.
  final void Function(String name, String? before, String content) onReplaced;
  final bool Function() isClosed;

  final _entries = <String, StateEntry>{};
  final _dirty = <String>{};

  /// What [flush] is writing, with the data keys that sign it.
  final _flushing = Map<StateEntry, Set<String>>.identity();
  Timer? _timer;

  DataState({
    required this.store,
    required this.outbox,
    required this.deletions,
    required this.keys,
    required this.publish,
    required this.wait,
    required this.onSet,
    required this.onReplaced,
    required this.isClosed,
  });

  Future<void> open() async => _entries.addAll(await store.state());

  StateEntry? operator [](String name) => _entries[name];

  Iterable<String> get names => _entries.keys;

  Iterable<MapEntry<String, StateEntry>> get entries => _entries.entries;

  void set(String name, String content) {
    if ((_entries[name]?.content ?? '') == content) return;
    _write(name, content);
    onSet(name);
  }

  /// Writes [content] later than what this device holds, and than [after].
  void _write(String name, String content, {int after = 0}) {
    final current = _entries[name];
    final last = max(after, current?.createdAt ?? 0);
    _entries[name] = _changed(current, (
      createdAt: max(_now(), last + 1),
      content: content,
    ));
    _dirty.add(name);
    _timer?.cancel();
    _timer = Timer(wait, flush);
  }

  static StateEntry _changed(StateEntry? current, StateVersion version) =>
      current?.changedTo(version) ?? StateEntry(version, dTags: {}, behind: {});

  /// Sets the [changes] in the settings that [name] holds at once. Null takes
  /// a setting away.
  void setSetting(String name, Map<String, Object?> changes) {
    final settings = {...settingsIn(_entries[name]?.content)};
    changes.forEach(
      (setting, value) =>
          value == null ? settings.remove(setting) : settings[setting] = value,
    );
    set(name, settings.isEmpty ? '' : jsonEncode(settings));
  }

  /// How much further than [other] the user read, as [version] says, when
  /// [name] is a read marker.
  static int _advance(String name, StateVersion version, StateVersion other) =>
      isReadMarker(name)
      ? readUpToIn(version.content) - readUpToIn(other.content)
      : 0;

  /// Positive when [version] wins over [other]: the same choice on every
  /// device, or each would keep its own.
  static int _compare(String name, StateVersion version, StateVersion other) =>
      [
        _advance(name, version, other),
        version.createdAt - other.createdAt,
        version.content.compareTo(other.content),
      ].firstWhere((difference) => difference != 0, orElse: () => 0);

  /// Takes in what a data key kept of [name] on its relays. The latest
  /// `created_at` wins, then the greatest content, or the read marker that
  /// covers more: it is written again when the relays would keep the other one.
  ///
  /// Two devices that wrote the same state before they saw each other gave it
  /// two `d` tags under each key: the one that holds the version that wins
  /// stays, and the other is deleted. What the known one holds may be older than
  /// what this device learned from another key.
  ///
  /// Whether it took the place of what this device held.
  Future<bool> merge(
    String name,
    String content, {
    required int createdAt,
    required String d,
    required String dataPubkey,
  }) async {
    final version = (createdAt: createdAt, content: content);
    final current = _entries[name];
    final known = current?.dTags[dataPubkey];
    final wins =
        current == null || _compare(name, version, current.version) > 0;
    final entry = wins ? _changed(current, version) : current;

    final bool stays;
    if (known == null) {
      stays = true;
    } else {
      final order = _compare(name, version, entry.heldBy(dataPubkey));
      stays = order > 0 || order == 0 && d.compareTo(known) < 0;
    }
    if (stays) {
      if (known != null && known != d) {
        deletions.deleteState(dataPubkey, known, createdAt: current!.createdAt);
      }
      deletions.keepState(dataPubkey, d);
      entry.holds(version, dataPubkey, d);
    } else if (known != d) {
      deletions.deleteState(dataPubkey, d, createdAt: createdAt);
    }

    if (wins) {
      onReplaced(name, current?.content, content);
      _entries[name] = entry;
      _dirty.remove(name);
    }
    // at one address, a relay keeps either of two versions of the same second
    final isDisputed =
        !wins &&
        createdAt == current.createdAt &&
        content != current.content &&
        entry.dTags[dataPubkey] == d &&
        (_dirty.contains(name) || !entry.behind.containsKey(dataPubkey));
    final advance = current == null
        ? 0
        : _advance(name, version, current.version);
    final mustRewrite =
        isDisputed ||
        advance > 0 && createdAt <= current!.createdAt ||
        advance < 0 && createdAt >= current!.createdAt;
    if (mustRewrite) {
      _write(name, entry.content, after: max(createdAt, current.createdAt));
    }
    if (!wins && !stays && !mustRewrite) return false;
    await store.putState(name, _entries[name]!);
    return wins;
  }

  /// Takes [name] away, for each device. Gives what this one has left to
  /// write, null when it held nothing by that name.
  Future<void>? forget(String name) {
    final entry = _entries.remove(name);
    if (entry == null) return null;
    _dirty.remove(name);
    entry.dTags.forEach(
      (dataPubkey, d) =>
          deletions.deleteState(dataPubkey, d, createdAt: entry.createdAt),
    );
    return store.deleteState(name);
  }

  /// Has the data keys sign what changed since they last did.
  Future<void> flush() async {
    final keys = this.keys();
    if (keys.isEmpty || isClosed()) return;
    for (final name in _dirty.toList()) {
      final entry = _entries[name];
      if (entry == null || !_dirty.remove(name)) continue;
      for (final key in keys) {
        _addressOf(entry, key);
      }
      _flushing[entry] = {for (final key in keys) key.publicKey};
      try {
        for (final key in keys) {
          await _publish(name, entry, key);
        }
      } finally {
        _flushing.remove(entry);
      }
      if (identical(_entries[name], entry)) await store.putState(name, entry);
    }
  }

  /// Whether [flush] has [dataPubkey] sign [entry], now or soon.
  bool _isFlushed(String name, StateEntry entry, String dataPubkey) =>
      _dirty.contains(name) &&
          keys().any((key) => key.publicKey == dataPubkey) ||
      (_flushing[entry]?.contains(dataPubkey) ?? false);

  /// Writes under [key] what it does not hold of the state on this device,
  /// but for what [flush] writes: the key would sign it twice.
  Future<void> copyTo(NostrSigner key) async {
    for (final MapEntry(key: name, value: entry) in _entries.entries.toList()) {
      if (isClosed()) return;
      if (outbox.holdsState(key.publicKey, entry.dTags[key.publicKey]) ||
          _isFlushed(name, entry, key.publicKey)) {
        continue;
      }
      await _publish(name, entry, key);
      if (!isClosed() && identical(_entries[name], entry)) {
        await store.putState(name, entry);
      }
    }
  }

  /// The `d` tag under which [key] writes [entry], and which holds it from now
  /// on. It is random and the name is encrypted: anyone can compute the id of a
  /// conversation from its pubkeys, and would recognize the data key.
  static String _addressOf(StateEntry entry, NostrSigner key) {
    final d = entry.dTags[key.publicKey] ?? hexOf(randomBytes(16));
    entry.holds(entry.version, key.publicKey, d);
    return d;
  }

  Future<void> _publish(String name, StateEntry entry, NostrSigner key) async {
    final d = _addressOf(entry, key);
    final event = await sealData(
      key,
      kind: kDataStateKind,
      tags: [
        ['d', d],
      ],
      content: {'name': name, 'content': entry.content},
      createdAt: entry.createdAt,
    );
    if (!isClosed()) await publish(event);
  }

  void cancel() => _timer?.cancel();

  static int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;
}
