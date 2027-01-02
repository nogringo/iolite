import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/link_previews.dart';

final _page = Uri.parse('https://example.com/a/page');

http.Response _html(String head, {String type = 'text/html; charset=utf-8'}) =>
    http.Response.bytes(
      utf8.encode(
        '<!DOCTYPE html><html><head>$head</head><body></body></html>',
      ),
      200,
      headers: {'content-type': type},
    );

void main() {
  test('a page is described by its Open Graph tags first', () {
    final preview = previewIn(
      '<head><title>Plain</title>'
      '<meta name="description" content="Plain words">'
      '<meta property="og:site_name" content="Gems">'
      '<meta property="og:title" content="Iolite &amp; its   colours">'
      '<meta property="og:description" content="A blue\n stone">'
      '<meta property="og:image" content="/og.png"></head>',
      _page,
    )!;
    expect(preview.site, 'Gems');
    expect(preview.title, 'Iolite & its colours');
    expect(preview.description, 'A blue stone');
    expect(preview.imageUrl, Uri.parse('https://example.com/og.png'));
  });

  test('without them, a page gives its title, its description and its '
      'domain', () {
    final preview = previewIn(
      '<head><title> Plain </title>'
      '<meta name="Description" content="Plain words"></head>',
      Uri.parse('https://www.example.com/'),
    )!;
    expect(preview.site, 'example.com');
    expect(preview.title, 'Plain');
    expect(preview.description, 'Plain words');
    expect(preview.imageUrl, isNull);
    expect(previewIn('<head><meta charset="utf-8"></head>', _page), isNull);
  });

  test('only a wide image spans the preview', () {
    LinkPreview withImage(double width, double height) =>
        LinkPreview(site: 'example.com', imageSize: Size(width, height));
    expect(withImage(1200, 630).hasBanner, isTrue);
    expect(withImage(300, 150).hasBanner, isFalse);
    expect(withImage(600, 600).hasBanner, isFalse);
    expect(const LinkPreview(site: 'example.com').hasBanner, isFalse);
  });

  test('only an address of the internet is fetched unasked', () {
    for (final url in [
      'https://example.com/',
      'http://sub.example.co.uk:8080/a',
    ]) {
      expect(isOnTheInternet(Uri.parse(url)), isTrue, reason: url);
    }
    for (final url in [
      'http://localhost/',
      'http://127.0.0.1/',
      'http://192.168.1.1/admin',
      'http://[::1]/',
      'http://0x7f.1/',
      'http://router.local/',
      'http://printer.lan/',
      'http://intranet/',
      'ftp://example.com/',
      'nostr:npub1',
    ]) {
      expect(isOnTheInternet(Uri.parse(url)), isFalse, reason: url);
    }
  });

  test(
    'a preview comes with its image, after the redirects of the page',
    () async {
      final image = File('test/fixtures/photo.png').readAsBytesSync();
      final asked = <String>[];
      final previews = LinkPreviews(
        MockClient((request) async {
          asked.add('${request.url}');
          return switch (request.url.path) {
            '/a/page' => http.Response(
              '',
              301,
              headers: {'location': 'https://www.example.com/b/'},
            ),
            '/b/' => _html(
              '<meta property="og:title" content="Gems">'
              '<meta property="og:image" content="pics/og.png">',
            ),
            '/b/pics/og.png' => http.Response.bytes(
              image,
              200,
              headers: {'content-type': 'image/png'},
            ),
            _ => http.Response('', 404),
          };
        }),
      );

      final preview = (await previews.of(_page))!;
      expect(preview.title, 'Gems');
      expect(preview.site, 'example.com');
      expect(preview.image, image);
      expect(preview.imageSize, const Size(48, 32));
      expect(previews.known(_page), same(preview));
      expect(asked, [
        'https://example.com/a/page',
        'https://www.example.com/b/',
        'https://www.example.com/b/pics/og.png',
      ]);

      await previews.of(_page);
      expect(asked, hasLength(3));
    },
  );

  test(
    'a page that leads off the internet, or is no page, gives none',
    () async {
      final asked = <String>[];
      final previews = LinkPreviews(
        MockClient((request) async {
          asked.add('${request.url}');
          return switch (request.url.host) {
            'example.com' => http.Response(
              '',
              302,
              headers: {'location': 'http://127.0.0.1/'},
            ),
            'example.org' => _html(
              '<meta property="og:title" content="Gems">',
              type: 'application/json',
            ),
            _ => _html('<meta property="og:title" content="Gems">'),
          };
        }),
      );
      expect(await previews.of(_page), isNull);
      expect(await previews.of(Uri.parse('https://example.org/')), isNull);
      expect(await previews.of(Uri.parse('http://192.168.1.1/')), isNull);
      expect(asked, ['https://example.com/a/page', 'https://example.org/']);
    },
  );

  test('a page in Latin-1 is read as such, and an image too large is left '
      'out', () async {
    final previews = LinkPreviews(
      MockClient((request) async {
        if (request.url.path == '/og.png') {
          return http.Response.bytes(
            List.filled(3 * 1024 * 1024, 0),
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        return http.Response.bytes(
          latin1.encode(
            '<html><head><meta http-equiv="Content-Type" '
            'content="text/html; charset=ISO-8859-1">'
            '<meta property="og:title" content="Été">'
            '<meta property="og:image" content="/og.png"></head>',
          ),
          200,
          headers: {'content-type': 'text/html'},
        );
      }),
    );
    final preview = (await previews.of(_page))!;
    expect(preview.title, 'Été');
    expect(preview.image, isNull);
  });

  test('a page whose tags come after a megabyte of scripts, as on YouTube, '
      'still has a preview', () async {
    final previews = LinkPreviews(
      MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          Stream.fromIterable([
            '<html><head><script>',
            for (var i = 0; i < 64; i++) 'x' * 16 * 1024,
            '</script><meta property="og:title" content="Gems"></head>',
          ]).transform(utf8.encoder),
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    expect((await previews.of(_page))?.title, 'Gems');
  });

  group('an address that leads straight to a file', () {
    final photo = File('test/fixtures/photo.png').readAsBytesSync();
    Future<LinkPreview?> previewOf(http.Response answer) =>
        LinkPreviews(MockClient((_) async => answer)).of(_page);

    test('gives an image itself', () async {
      final preview = (await previewOf(
        http.Response.bytes(photo, 200, headers: {'content-type': 'image/png'}),
      ))!;
      expect(preview.mimeType, 'image/png');
      expect(preview.image, photo);
      expect(preview.imageSize, const Size(48, 32));
    });

    test('gives the type and the size of an image too large, or that Flutter '
        'does not draw', () async {
      final large = (await previewOf(
        http.Response.bytes(
          Uint8List(3000000),
          200,
          headers: {'content-type': 'image/jpeg'},
        ),
      ))!;
      expect(large.mimeType, 'image/jpeg');
      expect(large.bytes, 3000000);
      expect(large.image, isNull);

      final drawing = (await previewOf(
        http.Response(
          '<svg/>',
          200,
          headers: {'content-type': 'image/svg+xml; charset=utf-8'},
        ),
      ))!;
      expect(drawing.mimeType, 'image/svg+xml');
      expect(drawing.image, isNull);
    });

    test('gives the type and the size of a video, which is not '
        'downloaded', () async {
      var stopped = false;
      final film = StreamController<List<int>>(onCancel: () => stopped = true);
      final previews = LinkPreviews(
        MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            film.stream,
            200,
            contentLength: 42000000,
            headers: {'content-type': 'video/mp4'},
          ),
        ),
      );
      final preview = (await previews.of(
        Uri.parse('https://www.example.com/film.mp4'),
      ))!;
      expect(preview.site, 'example.com');
      expect(preview.isVideo, isTrue);
      expect(preview.bytes, 42000000);
      expect(stopped, isTrue);
    });

    test('gives nothing when nostr.build no longer has it, and leads to the '
        'picture of an animal', () async {
      final asked = <String>[];
      final previews = LinkPreviews(
        MockClient((request) async {
          asked.add(request.url.host);
          return request.url.host == 'image.nostr.build'
              ? http.Response(
                  '',
                  302,
                  headers: {
                    'location': 'https://cdn.nostr.build/404/v2/lion.jpg',
                    'x-status': '404',
                  },
                )
              : http.Response.bytes(
                  photo,
                  200,
                  headers: {'content-type': 'image/png'},
                );
        }),
      );
      expect(
        await previews.of(Uri.parse('https://image.nostr.build/gone.png')),
        isNull,
      );
      expect(asked, ['image.nostr.build']);
    });
  });

  test('a site that does not answer in time gives none', () async {
    final previews = LinkPreviews(
      MockClient.streaming((request, _) async {
        final abort = (request as http.Abortable).abortTrigger!;
        await abort;
        throw http.RequestAbortedException(request.url);
      }),
      timeout: const Duration(milliseconds: 50),
    );
    expect(await previews.of(_page), isNull);
  });
}
