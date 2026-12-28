import 'package:collection/collection.dart' show IterableExtension;
import 'package:dostr_core/dostr_core.dart';

import 'data_state.dart';
import 'models.dart';
import 'scheduler_client.dart';
import 'scheduler_directory.dart';

/// The schedulers the user leaves the messages to send later with, the same
/// on each of their devices: the one iolite proposes, unless they picked
/// others.
class PickedSchedulers {
  final DataState state;

  /// Where the messages to send later are left, unless the user picked others.
  final Scheduler defaultScheduler;
  final SchedulerDirectory directory;

  /// Whether this device reaches a data key to write with.
  final bool Function() canWrite;
  final bool Function() isClosing;

  PickedSchedulers({
    required this.state,
    required this.defaultScheduler,
    required this.directory,
    required this.canWrite,
    required this.isClosing,
  });

  /// Where the messages to send later are left. Each one gets them all, so
  /// they go out even when another is down.
  List<Scheduler> get all => [
    for (final (:scheduler, name: _) in _picked) scheduler,
  ];

  /// What [scheduler] calls itself when the user picked it, or the host of its
  /// relay.
  String nameOf(Scheduler scheduler) =>
      _picked
          .firstWhereOrNull((e) => e.scheduler.pubkey == scheduler.pubkey)
          ?.name ??
      Uri.parse(scheduler.relay).host;

  List<({Scheduler scheduler, String? name})> get _picked {
    final settings = settingsIn(state[kSettingsState]?.content);
    final picked = <String, ({Scheduler scheduler, String? name})>{};
    if (settings[kSchedulersSetting] case final List<Object?> entries) {
      for (final entry in entries) {
        if (entry case {
          'pubkey': final String pubkey,
          'relay': final String url,
          'name': final String? name,
        }) {
          final relay = pubkey == defaultScheduler.pubkey
              ? defaultScheduler.relay
              : RelayUrl.tryParse(url);
          if (relay == null) continue;
          picked[pubkey] = (
            scheduler: (pubkey: pubkey, relay: relay),
            name: name,
          );
        }
      }
    }
    return picked.isEmpty
        ? [(scheduler: defaultScheduler, name: null)]
        : picked.values.take(kMaxSchedulers).toList();
  }

  void _pick(List<({Scheduler scheduler, String? name})> picked) {
    final isDefault =
        picked.length == 1 && picked.single.scheduler == defaultScheduler;
    state.setSetting(kSettingsState, {
      kSchedulersSetting: isDefault
          ? null
          : [
              for (final (:scheduler, :name) in picked)
                {
                  'pubkey': scheduler.pubkey,
                  'relay': scheduler.relay,
                  'name': name,
                },
            ],
    });
  }

  /// Leaves the next messages with the scheduler [pubkey] too, which calls
  /// itself [name], on each device of the user. It is looked for on [hints]
  /// besides its own relays.
  ///
  /// Throws a [ScheduleException] when it does not take a test.
  Future<void> add(
    String pubkey, {
    String? name,
    List<RelayUrl> hints = const [],
  }) async {
    if (!canWrite()) {
      throw StateError('No data key of the dm scope is reachable here');
    }
    bool isFree() =>
        _picked.length < kMaxSchedulers &&
        all.every((scheduler) => scheduler.pubkey != pubkey);
    if (!isFree()) return;
    final found = pubkey == defaultScheduler.pubkey
        ? defaultScheduler
        : await directory.reach(pubkey, hints: hints);
    // another device may have changed them in the meantime
    if (isClosing() || !isFree()) return;
    _pick([..._picked, (scheduler: found, name: name)]);
  }

  /// Leaves no more message with the scheduler [pubkey], unless it is the only
  /// one. Those it has stay there.
  void remove(String pubkey) {
    final others = _picked.where((e) => e.scheduler.pubkey != pubkey).toList();
    if (others.isNotEmpty) _pick(others);
  }
}
