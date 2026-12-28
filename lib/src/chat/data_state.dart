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
    final current = _entries[name];
    if ((current?.content ?? '') == content) return;
    _write(
      name,
      content,
      after: current?.createdAt ?? 0,
      dTags: current?.dTags ?? {},
    );
    onSet(name);
  }

  void _write(
    String name,
    String content, {
    required int after,
    required Map<String, String> dTags,
  }) {
    _entries[name] = StateEntry(
      createdAt: max(_now(), after + 1),
      content: content,
      dTags: dTags,
    );
    _dirty.add(name);
    _timer?.cancel();
    _timer = Timer(wait, flush);
  }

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

  /// Takes in what a data key kept of [name] on its relays. The latest
  /// `created_at` wins, then the greatest content, or the read marker that
  /// covers more: it is written again when the relays would keep the other one.
  /// Two devices that wrote the same state before they saw each other gave it
  /// two `d` tags: one is deleted.
  ///
  /// Whether it took the place of what this device held.
  Future<bool> merge(
    String name,
    String content, {
    required int createdAt,
    required String d,
    required String dataPubkey,
  }) async {
    final current = _entries[name];
    final known = current?.dTags[dataPubkey];
    final advance = current == null || !isReadMarker(name)
        ? 0
        : readUpToIn(content) - readUpToIn(current.content);
    // the same choice on every device, or each would keep its own
    final wins =
        current == null ||
        [
              advance,
              createdAt - current.createdAt,
              content.compareTo(current.content),
              known?.compareTo(d) ?? 0,
            ].firstWhere((difference) => difference != 0, orElse: () => 0) >
            0;
    // at one address, a relay keeps either of two versions of the same second
    final isDisputed =
        current != null &&
        !wins &&
        createdAt == current.createdAt &&
        content != current.content &&
        (known ?? d) == d;
    final mustRewrite =
        current != null &&
        (isDisputed ||
            advance > 0 && createdAt <= current.createdAt ||
            advance < 0 && createdAt >= current.createdAt);
    if (!wins && known != null) {
      if (known != d) {
        deletions.deleteState(dataPubkey, d, createdAt: createdAt);
      }
      if (!mustRewrite) return false;
    } else {
      if (known != null && known != d) {
        deletions.deleteState(dataPubkey, known, createdAt: current!.createdAt);
      }
      deletions.keepState(dataPubkey, d);
    }
    final dTags = current?.dTags ?? {};
    if (wins || known == null) dTags[dataPubkey] = d;
    if (wins) {
      onReplaced(name, current?.content, content);
      _entries[name] = StateEntry(
        createdAt: createdAt,
        content: content,
        dTags: dTags,
      );
      _dirty.remove(name);
    }
    if (mustRewrite) {
      _write(
        name,
        wins ? content : current.content,
        after: max(createdAt, current.createdAt),
        dTags: dTags,
      );
    }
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
        await _publish(name, entry, key);
      }
      if (identical(_entries[name], entry)) await store.putState(name, entry);
    }
  }

  /// Writes under [key] what it does not hold of the state on this device.
  Future<void> copyTo(NostrSigner key) async {
    for (final MapEntry(key: name, value: entry) in _entries.entries.toList()) {
      if (isClosed()) return;
      if (outbox.holdsState(key.publicKey, entry.dTags[key.publicKey])) {
        continue;
      }
      await _publish(name, entry, key);
      if (!isClosed() && identical(_entries[name], entry)) {
        await store.putState(name, entry);
      }
    }
  }

  /// The `d` tag is random and the name is encrypted: anyone can compute the
  /// id of a conversation from its pubkeys, and would recognize the data key.
  Future<void> _publish(String name, StateEntry entry, NostrSigner key) async {
    final d = entry.dTags[key.publicKey] ??= hexOf(randomBytes(16));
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
