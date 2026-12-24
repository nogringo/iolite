import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/media_metadata.dart';
import 'package:iolite/src/storage/local_file.dart';

/// Each was shot at the Eiffel Tower, as its metadata says.
const _photos = {
  'photo.jpg': 'image/jpeg',
  'photo.png': 'image/png',
  'photo.webp': 'image/webp',
  'photo.heic': 'image/heic',
};
const _films = {'film.mp4': 'video/mp4', 'film.mov': 'video/quicktime'};

Uint8List _read(String name) => File('test/fixtures/$name').readAsBytesSync();

/// The fixture [name] once cleaned, a film on the disk.
Future<Uint8List> _cleaned(String name) async {
  if (_photos[name] case final mimeType?) {
    return withoutMetadata(_read(name), mimeType)!;
  }
  final film = await LocalFile.of(_read(name));
  expect(await cleanFilm(film, _films[name]!), isTrue);
  final clean = await film.read();
  await film.discard();
  return clean;
}

Future<(ui.Image, ByteData)> _pixels(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final image = (await codec.getNextFrame()).image;
  return (image, (await image.toByteData())!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final name in [..._photos.keys, ..._films.keys]) {
    test('$name loses what its camera wrote', () async {
      final bytes = _read(name);
      final text = latin1.decode(bytes);
      expect(
        ['Canon', 'Paris', '+48.8584'].where(text.contains),
        isNotEmpty,
        reason: 'the fixture says nothing',
      );

      final clean = latin1.decode(await _cleaned(name));
      for (final told in ['Canon', 'Paris', '+48.8584', 'xmpmeta']) {
        expect(clean, isNot(contains(told)));
      }
    });
  }

  for (final name in ['photo.jpg', 'photo.png', 'photo.webp']) {
    test('$name keeps its pixels and its orientation', () async {
      final bytes = _read(name);
      final (before, pixelsBefore) = await _pixels(bytes);
      final (after, pixelsAfter) = await _pixels(
        withoutMetadata(bytes, _photos[name]!)!,
      );
      expect((after.width, after.height), (before.width, before.height));
      expect(
        pixelsAfter.buffer.asUint8List(),
        pixelsBefore.buffer.asUint8List(),
      );
    });
  }

  test('a film keeps its frames where they were', () async {
    for (final name in _films.keys) {
      final bytes = _read(name), clean = await _cleaned(name);
      expect(clean, hasLength(bytes.length));
      final mdat = latin1.decode(bytes).indexOf('mdat');
      final size = ByteData.sublistView(bytes).getUint32(mdat - 4);
      expect(
        clean.sublist(mdat - 4, mdat - 4 + size),
        bytes.sublist(mdat - 4, mdat - 4 + size),
      );
    }
  });

  test('a film it cannot clean stays as it was', () async {
    final noise = Uint8List.fromList(List.generate(64, (i) => i));
    // what is cut in the middle of a box
    final cut = Uint8List.sublistView(_read('film.mov'), 0, 1000);
    for (final bytes in [noise, cut, Uint8List(0)]) {
      final film = await LocalFile.of(bytes);
      for (final mimeType in [..._films.values, 'video/x-msvideo']) {
        expect(await cleanFilm(film, mimeType), isFalse);
      }
      expect(await film.read(), bytes);
      await film.discard();
    }
  });

  test('what follows the image of a JPEG is dropped', () {
    final bytes = Uint8List.fromList([
      ..._read('photo.jpg'),
      ...ascii.encode('a film shot in Paris'),
    ]);
    final clean = withoutMetadata(bytes, 'image/jpeg')!;
    expect(latin1.decode(clean), isNot(contains('Paris')));
    expect(clean.sublist(clean.length - 2), [0xFF, 0xD9]);
  });

  test('an image it cannot clean is told apart from a file with nothing to '
      'remove', () {
    final bytes = Uint8List.fromList(List.generate(64, (i) => i));
    for (final mimeType in [..._photos.values, ..._films.values]) {
      expect(withoutMetadata(bytes, mimeType), isNull, reason: mimeType);
    }
    expect(withoutMetadata(bytes, 'image/tiff'), isNull);
    expect(withoutMetadata(Uint8List(0), 'image/jpeg'), isNull);
    expect(withoutMetadata(bytes, 'application/pdf'), same(bytes));
    expect(withoutMetadata(bytes, 'image/gif'), same(bytes));
  });
}
