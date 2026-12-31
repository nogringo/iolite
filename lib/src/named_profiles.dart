import 'package:dostr_core/dostr_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'profiles.dart';

/// The profiles as one identity of the user sees them: under the names it gave
/// people, which the other identities of the device do not have.
class NamedProfiles extends ChangeNotifier implements Profiles {
  final Profiles _profiles;

  /// The name the user gave a pubkey, null without one.
  final String? Function(String pubkey) _given;

  /// Tells when those names change.
  final Listenable? _changes;

  NamedProfiles(this._profiles, this._given, [this._changes]);

  Profile? _named(String pubkey, Profile? profile) => switch (_given(pubkey)) {
    null => profile,
    final name => (profile ?? const Profile()).underName(name),
  };

  @override
  Profile? known(String pubkey) => _named(pubkey, _profiles.known(pubkey));

  @override
  Future<Profile?> of(String pubkey) {
    final reading = _profiles.of(pubkey);
    if (_given(pubkey) == null) return reading;
    // a new future at each call would have its FutureBuilder wait each time
    return _profiles.known(pubkey) == null
        ? reading.then((profile) => _named(pubkey, profile))
        : SynchronousFuture(known(pubkey));
  }

  @override
  ImageProvider pictureAt(String url) => _profiles.pictureAt(url);

  @override
  Future<void> forget() => _profiles.forget();

  @override
  void show(Nip01Event event) => _profiles.show(event);

  @override
  void showMeanwhile(String pubkey, Profile profile) =>
      _profiles.showMeanwhile(pubkey, profile);

  @override
  Future<void> readMeanwhile(Iterable<String> pubkeys) =>
      _profiles.readMeanwhile(pubkeys);

  @override
  void addListener(VoidCallback listener) {
    _profiles.addListener(listener);
    _changes?.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    _profiles.removeListener(listener);
    _changes?.removeListener(listener);
  }

  // a screen makes one at each build, which listens to the same as the last
  @override
  bool operator ==(Object other) =>
      other is NamedProfiles &&
      other._profiles == _profiles &&
      other._given == _given &&
      other._changes == _changes;

  @override
  int get hashCode => Object.hash(_profiles, _given, _changes);
}
