import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';

/// The lists the fetchers found since the app started, and the ones this
/// device published: saved here, a list is read at once, before a relay
/// gives it back.
class MemoryEventCache implements ReplaceableEventCache {
  final _events = <(int, String, String?), Nip01Event>{};

  @override
  Future<Nip01Event?> load({
    required int kind,
    required String pubkey,
    String? dTag,
  }) async => _events[(kind, pubkey, dTag)];

  @override
  Future<void> save(Nip01Event event) async {
    final addressable = event.kind >= 30000 && event.kind < 40000;
    final key = (event.kind, event.pubkey, addressable ? event.dTag : null);
    final held = _events[key];
    // a lookup that started before a newer version was saved may end after
    if (held == null || event.createdAt >= held.createdAt) _events[key] = event;
  }

  /// Forgets what [pubkey] published.
  void forget(String pubkey) =>
      _events.removeWhere((_, event) => event.pubkey == pubkey);
}
