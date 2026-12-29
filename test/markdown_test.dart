import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/ui/markdown.dart';

/// Each piece as its text in the marks of its look.
String _shown(String text) => markdownOf(text).map((piece) {
  var shown = piece.text;
  if (piece.code) shown = '<code>$shown</code>';
  if (piece.italic) shown = '<i>$shown</i>';
  if (piece.bold) shown = '<b>$shown</b>';
  if (piece.link case final link?) shown = '<a $link>$shown</a>';
  return shown;
}).join();

void main() {
  test('bold, italics and code lose their marks', () {
    expect(
      _shown('**bold**, *it* and _it_'),
      '<b>bold</b>, <i>it</i> and <i>it</i>',
    );
    expect(_shown('***both*** __bold__'), '<b><i>both</i></b> <b>bold</b>');
    expect(_shown('run `npm i **x**` now'), 'run <code>npm i **x**</code> now');
    expect(_shown('``a `b` c``'), '<code>a `b` c</code>');
    expect(
      _shown('**bold *in* it**'),
      '<b>bold </b><b><i>in</i></b><b> it</b>',
    );
  });

  test('a mark a letter or a figure touches stays', () {
    expect(_shown('snake_case_name and 2*3*4'), 'snake_case_name and 2*3*4');
    expect(_shown('a * b * c, **open, ;-*'), 'a * b * c, **open, ;-*');
    expect(_shown('**half*'), '**half*');
  });

  test('a mark does not go into an address', () {
    expect(
      _shown('see https://example.com/_a_/b and **https://x.com**'),
      'see <a https://example.com/_a_/b>https://example.com/_a_/b</a> and '
      '<a https://x.com><b>https://x.com</b></a>',
    );
    expect(_shown('`https://example.com`'), '<code>https://example.com</code>');
  });

  test('a link shows its address after its text when they differ', () {
    expect(
      _shown('[the docs](https://example.com/docs)'),
      'the docs (<a https://example.com/docs>https://example.com/docs</a>)',
    );
    expect(
      _shown('[example.com](https://example.com/)'),
      '<a https://example.com/>https://example.com/</a>',
    );
    expect(
      _shown('[gem](https://en.wikipedia.org/wiki/Iolite_(gem)).'),
      'gem (<a https://en.wikipedia.org/wiki/Iolite_(gem)>'
      'https://en.wikipedia.org/wiki/Iolite_(gem)</a>).',
    );
    expect(_shown('[x](javascript:alert(1))'), '[x](javascript:alert(1))');
  });

  test('the items of a list start with a bullet', () {
    expect(
      _shown('- one\n  * two\n+ three\n1. four'),
      '• one\n  • two\n• three\n1. four',
    );
    expect(_shown('-5 degrees\n- \n* *it*'), '-5 degrees\n- \n• <i>it</i>');
  });

  test('a block of code keeps its lines and its marks', () {
    expect(
      _shown('before\n```dart\nfinal a = b * c * d;\n  **x**\n```\nafter'),
      'before\n<code>final a = b * c * d;\n  **x**</code>\nafter',
    );
    expect(_shown('```\nnot closed *x*'), '```\nnot closed <i>x</i>');
  });

  test('the plain text has neither marks nor addresses hidden', () {
    expect(
      plainTextOf('I *really* mean [it](https://a.test)', (_) => ''),
      'I really mean it (https://a.test)',
    );
  });
}
