import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/relay_note.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('what a relay said follows its note, without its prefix', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final fr = lookupAppLocalizations(const Locale('fr'));
    const note = 'Refuses the messages sent to you';
    expect(noteWithDetail(en, note, 'blocked'), note);
    expect(noteWithDetail(en, note, 'blocked: '), note);
    expect(noteWithDetail(en, note, ''), note);
    expect(
      noteWithDetail(en, note, 'restricted: not on the list'),
      '$note: not on the list',
    );
    expect(noteWithDetail(en, note, 'no thanks'), '$note: no thanks');
    expect(noteWithDetail(fr, 'Refuse', 'pow: 20 bits'), 'Refuse : 20 bits');
  });
}
