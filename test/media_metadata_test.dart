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

List<int> _uint32(int value) =>
    Uint8List.sublistView(ByteData(4)..setUint32(0, value));

List<int> _box(String type, List<int> body) => [
  ..._uint32(body.length + 8),
  ...ascii.encode(type),
  ...body,
];

/// A film whose frames alternate with what the camera measured, in a track of
/// the [handler] whose places are on 64 bits when [isWide].
Uint8List _measuredFilm({
  String handler = 'meta',
  bool isWide = false,
  List<int> last = const [],
}) {
  const pieces = ['frame-1', '+48.8584 a', '+2.29 b', 'frame-two', '+48.8590'];
  final places = <int>[];
  final media = <int>[];
  for (final piece in pieces) {
    // the boxes before are 'ftyp' and the start of 'mdat'
    places.add(8 + 4 + 8 + media.length);
    media.addAll(ascii.encode(piece));
  }
  List<int> track(
    String handler,
    List<int> sizes,
    List<(int, int)> runs,
    List<int> chunks,
  ) => _box('trak', [
    ..._box('mdia', [
      ..._box('hdlr', [
        ...List.filled(8, 0),
        ...ascii.encode(handler),
        ...List.filled(12, 0),
      ]),
      ..._box('minf', [
        ..._box('stbl', [
          ..._box('stsz', [
            for (final value in [0, 0, sizes.length, ...sizes])
              ..._uint32(value),
          ]),
          ..._box('stsc', [
            for (final value in [0, runs.length]) ..._uint32(value),
            for (final (first, count) in runs)
              for (final value in [first, count, 1]) ..._uint32(value),
          ]),
          ..._box(isWide ? 'co64' : 'stco', [
            for (final value in [0, chunks.length]) ..._uint32(value),
            for (final place in chunks) ...[
              if (isWide) ..._uint32(0),
              ..._uint32(place),
            ],
          ]),
        ]),
      ]),
    ]),
  ]);
  return Uint8List.fromList([
    ..._box('ftyp', ascii.encode('isom')),
    ..._box('mdat', media),
    ..._box('moov', [
      ...track('vide', [7, 9], [(1, 1)], [places[0], places[3]]),
      // two samples in its first chunk, one in the other
      ...track(handler, [10, 7, 8], [(1, 2), (2, 1)], [places[1], places[4]]),
    ]),
    ...last,
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a film loses what an action camera measured all along', () async {
    for (final isWide in [false, true]) {
      final bytes = _measuredFilm(isWide: isWide);
      final film = await LocalFile.of(bytes);
      expect(await cleanFilm(film, 'video/mp4'), isTrue);
      final clean = await film.read();
      await film.discard();
      expect(clean, hasLength(bytes.length));

      final before = latin1.decode(bytes), after = latin1.decode(clean);
      for (final told in ['+48', '+2', 'meta']) {
        expect(before, contains(told));
        expect(after, isNot(contains(told)));
      }
      for (final frame in ['frame-1', 'frame-two']) {
        expect(after.indexOf(frame), before.indexOf(frame));
      }
      // the track of the frames is as it was, and nothing moved
      final measures = before.lastIndexOf('trak');
      final frames = before.indexOf('moov');
      expect(clean.sublist(frames, measures), bytes.sublist(frames, measures));
      expect(after.substring(measures, measures + 4), 'free');
    }
  });

  test('a film keeps the tracks that are read, and one that says its places '
      'elsewhere stays as it was', () async {
    Future<void> expectSame(Uint8List bytes, {required bool isClean}) async {
      final film = await LocalFile.of(bytes);
      expect(await cleanFilm(film, 'video/mp4'), isClean);
      expect(await film.read(), bytes);
      await film.discard();
    }

    await expectSame(_measuredFilm(handler: 'text'), isClean: true);
    await expectSame(_measuredFilm(handler: 'tmcd'), isClean: true);
    await expectSame(_measuredFilm(last: _box('moof', [])), isClean: false);
    // a chunk that is not in the media
    final lost = _measuredFilm();
    final places = latin1.decode(lost).lastIndexOf('stco') + 12;
    ByteData.sublistView(lost).setUint32(places, 2);
    await expectSame(lost, isClean: false);
  });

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
