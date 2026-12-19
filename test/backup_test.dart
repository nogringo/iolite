import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/backup.dart';
import 'package:iolite/src/ui/l10n.dart';

void main() {
  String newKey() => const Bip340SignerFactory().generateKeyPair().privateKey;
  String nsec(String key) => Nsec(key).encode();

  for (final locale in AppLocalizations.supportedLocales) {
    test('the $locale backup gives its keys back, even on one line', () {
      final l10n = lookupAppLocalizations(locale);
      final [identity, data, second] = [newKey(), newKey(), newKey()];
      final backup = [
        l10n.backupIdentityLine(nsec(identity)),
        l10n.backupDataKeyLine(nsec(data)),
        l10n.backupDataKeyLine(nsec(second)),
      ].join('\n');

      expect(privateKeysIn(backup), [identity, data, second]);
      // what a single line field makes of it
      expect(privateKeysIn(backup.replaceAll('\n', '')), [
        identity,
        data,
        second,
      ]);
    });
  }

  test('an nsec alone is read as it was', () {
    final key = newKey();
    expect(privateKeysIn(' ${nsec(key)}\n'), [key]);
  });

  test('a damaged key is refused, not left out', () {
    final damaged = nsec(newKey());
    final last = damaged[damaged.length - 1];
    final wrong =
        '${damaged.substring(0, damaged.length - 1)}${last == 'q' ? 'p' : 'q'}';
    expect(
      () => privateKeysIn('${nsec(newKey())}\n$wrong'),
      throwsFormatException,
    );
    expect(() => privateKeysIn('not a key'), throwsFormatException);
  });
}
