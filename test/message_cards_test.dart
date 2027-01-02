import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/message_cards.dart';

final _file = 'https://blossom.example.com/${'a' * 64}';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  String shown(String text) => wordsOf(en, text, (pubkey) => pubkey);

  test(
    'the address of an image or of a video is named after its extension',
    () {
      expect(shown('$_file.jpg'), 'Image');
      expect(shown('$_file.WEBP?w=400#top'), 'Image');
      expect(shown('$_file.mp4'), 'Video');
      expect(
        shown('my dog\n$_file.png\non the beach'),
        'my dog\nImage\non the '
        'beach',
      );
      expect(
        shown('see $_file.png, or example.com/film.mov.'),
        'see Image, or '
        'Video.',
      );
    },
  );

  test(
    'the marks around the address of an image or of a video do not stay',
    () {
      expect(shown('**$_file.png**'), 'Image');
      expect(shown('[my film]($_file.mp4)'), 'my film (Video)');
      expect(shown('[$_file.mp4]($_file.mp4)'), 'Video');
    },
  );

  test('any other address stays, and so does one in marks of code', () {
    for (final text in [
      _file,
      '$_file.pdf',
      '$_file.mp3',
      'https://example.com/dog.png/about',
      'https://example.com/?image=dog.png',
      'https://example.com/src/main.ts',
      'dog.png',
    ]) {
      expect(shown(text), text);
    }
    expect(shown('`$_file.png`'), '$_file.png');
  });
}
