import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/ui/custom_emoji.dart';
import 'package:iolite/src/ui/link_text.dart';
import 'package:iolite/src/ui/markdown.dart';
import 'package:material_ui/material_ui.dart';

List<String> _found(String text) => [
  for (final link in linksIn(text)) text.substring(link.start, link.end),
];

void main() {
  test('an address stops where the sentence goes on', () {
    expect(_found('see https://example.com/a?b=c#d, then'), [
      'https://example.com/a?b=c#d',
    ]);
    expect(_found('Really (https://example.com)?!'), ['https://example.com']);
    expect(_found('"http://example.com".'), ['http://example.com']);
    expect(_found('one https://a.test/x\nhttps://b.test/y two'), [
      'https://a.test/x',
      'https://b.test/y',
    ]);
  });

  test('a parenthesis the address opened belongs to it', () {
    expect(_found('https://en.wikipedia.org/wiki/Iolite_(gem)'), [
      'https://en.wikipedia.org/wiki/Iolite_(gem)',
    ]);
    expect(_found('(https://en.wikipedia.org/wiki/Iolite_(gem))'), [
      'https://en.wikipedia.org/wiki/Iolite_(gem)',
    ]);
  });

  test('an address without its scheme opens with https', () {
    final link = linksIn('on www.example.com.').single;
    expect(link.uri, Uri.parse('https://www.example.com'));
    expect(linksIn('HTTPS://Example.com').single.uri.host, 'example.com');
  });

  test('a domain alone is an address when its ending is a common one', () {
    expect(_found('see nostrmail.org, or bbc.co.uk/news.'), [
      'nostrmail.org',
      'bbc.co.uk/news',
    ]);
    expect(
      linksIn('(Nostrmail.org)').single.uri,
      Uri.parse('https://nostrmail.org'),
    );
    expect(linksIn('httpbin.org').single.uri.host, 'httpbin.org');
  });

  test('what only looks like an address is text', () {
    expect(_found('www. and www.nothing, https:// or javascript:alert(1)'), []);
    expect(_found('mail@example.com awww.example'), []);
    expect(_found('README.md, app.py, Safari.app, example.com.au'), []);
    expect(_found('contact.me@example.org'), []);
  });

  testWidgets('a custom emoji takes the place of its shortcode', (
    tester,
  ) async {
    final image = Uri.parse('https://example.com/soapbox.png');
    await tester.pumpWidget(
      MaterialApp(
        home: LinkText(
          'a :soapbox::soapbox: b :unknown: https://example.com/:soapbox:',
          style: const TextStyle(fontSize: 15),
          onOpen: (_) {},
          nameOf: (_) => '',
          emojis: {'soapbox': image},
        ),
      ),
    );
    // not inside an address
    final shown = tester.widgetList<CustomEmoji>(find.byType(CustomEmoji));
    expect(shown.map((emoji) => (emoji.emoji, emoji.image)), [
      (':soapbox:', image),
      (':soapbox:', image),
    ]);
  });

  testWidgets('markdown loses its marks, and the address of a link opens', (
    tester,
  ) async {
    final opened = <Uri>[];
    await tester.pumpWidget(
      MaterialApp(
        home: LinkText(
          '**bold** and [docs](https://a.test/d)',
          style: const TextStyle(fontSize: 15),
          onOpen: opened.add,
          nameOf: (_) => '',
        ),
      ),
    );
    final text = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(text.textSpan!.toPlainText(), 'bold and docs (https://a.test/d)');
    final spans = text.textSpan!.children!.cast<TextSpan>();
    expect(spans.first.style?.fontWeight, FontWeight.w700);
    final link = spans.singleWhere((span) => span.recognizer != null);
    expect(link.text, 'https://a.test/d');
    (link.recognizer! as TapGestureRecognizer).onTap!();
    expect(opened, [Uri.parse('https://a.test/d')]);
  });
}
