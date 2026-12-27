import 'package:dostr_core/dostr_core.dart';

import 'profiles.dart';

typedef FoundPerson = ({String pubkey, Profile profile});

/// Finds people by their name, on a relay that searches the profiles (NIP-50).
class PeopleSearch {
  static const _limit = 20;
  static const _longestName = 50;
  static final _key = RegExp(
    r'n(?:sec|cryptsec|pub|profile)1',
    caseSensitive: false,
  );

  final RelayReqs reqs;
  final RelayUrl relay;
  final Duration timeout;

  const PeopleSearch({
    required this.reqs,
    required this.relay,
    this.timeout = const Duration(seconds: 5),
  });

  /// Whether [text] may be a name. Nothing else is to leave the device: a
  /// secret key or a message may have been pasted by mistake.
  static bool mayBeName(String text) =>
      text.isNotEmpty &&
      text.length <= _longestName &&
      !text.contains('@') &&
      !_key.hasMatch(text);

  /// Those who go by [name], in the order of the relay, or null when it did
  /// not answer.
  Future<List<FoundPerson>?> find(String name) async {
    final req = reqs.req(
      relays: {
        relay: [
          Filter(kinds: [0], search: name, limit: _limit),
        ],
      },
      // it has no need to know who looks
      auth: const AuthPolicy.never(),
      timeout: timeout,
    );
    final found = <String, Profile>{};
    await for (final RelayReqEvent(:event) in req.events) {
      found[event.pubkey] ??= Profile.fromContent(event.content);
    }
    final outcome = (await req.done)[relay];
    if (found.isEmpty && outcome?.status != RelayRequestStatus.eose) {
      return null;
    }
    return [
      for (final MapEntry(key: pubkey, value: profile) in found.entries)
        (pubkey: pubkey, profile: profile),
    ];
  }
}
