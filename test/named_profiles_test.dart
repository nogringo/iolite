import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/named_profiles.dart';
import 'package:iolite/src/profiles.dart';

import 'fake_calls.dart';

/// Nobody has a profile.
class _NoOne extends NamedAll {
  _NoOne() : super('');

  @override
  Profile? known(String pubkey) => null;
}

void main() {
  const alice = 'alice', bob = 'bob';
  final given = {alice: 'Mum'};
  String? nameOf(String pubkey) => given[pubkey];

  test('the name the user gave takes the place of the public one, which stays '
      'known', () async {
    final public = NamedAll('Alice');
    final profiles = NamedProfiles(public, nameOf);
    expect(profiles.known(alice)!.name, 'Mum');
    expect(profiles.known(alice)!.publicName, 'Alice');
    expect(profiles.known(alice)!.names, {'Mum', 'Alice'});
    expect((await profiles.of(alice))!.name, 'Mum');
    expect(profiles.known(bob)!.names, {'Alice'});
    // those of the other identities of the device
    expect(public.known(alice)!.names, {'Alice'});
  });

  test('someone without a profile has the name the user gave', () async {
    final profiles = NamedProfiles(_NoOne(), nameOf);
    expect(profiles.known(alice)!.names, {'Mum'});
    expect(profiles.nameOf(alice), 'Mum');
    expect((await profiles.of(alice))!.publicName, isNull);
    expect(profiles.known(bob), isNull);
    expect(await profiles.of(bob), isNull);
  });

  test('it tells when a profile or a given name changes', () {
    final public = NamedAll('Alice');
    final changes = ValueNotifier(0);
    var told = 0;
    void onChanged() => told++;
    NamedProfiles(public, nameOf, changes).addListener(onChanged);
    changes.value++;
    public.notifyListeners();
    expect(told, 2);

    final same = NamedProfiles(public, nameOf, changes);
    expect(same, NamedProfiles(public, nameOf, changes));
    same.removeListener(onChanged);
    changes.value++;
    public.notifyListeners();
    expect(told, 2);
  });
}
