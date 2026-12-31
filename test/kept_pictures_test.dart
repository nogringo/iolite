@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/kept_pictures_io.dart';

const _bob = 'https://pictures.test/bob';
const _carol = 'https://pictures.test/carol';

Future<Uint8List> _png(int width, int height) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawPaint(ui.Paint());
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  return png!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory folder;
  late List<String> asked;
  late http.Response Function(String url) answer;

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('pictures');
    asked = [];
  });

  tearDown(() => folder.delete(recursive: true));

  KeptPictures launch() {
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    return KeptPictures(
      folder,
      MockClient((request) async {
        asked.add('${request.url}');
        return answer('${request.url}');
      }),
    );
  }

  /// The size at which [picture] shows.
  Future<(int, int)> shown(ImageProvider picture) {
    final size = Completer<(int, int)>();
    picture
        .resolve(ImageConfiguration.empty)
        .addListener(
          ImageStreamListener((image, _) {
            size.complete((image.image.width, image.image.height));
          }, onError: (error, _) => size.completeError(error)),
        );
    return size.future;
  }

  File only() => folder.listSync().whereType<File>().singleWhere(
    // one is being written
    (file) => !file.path.endsWith('.part'),
  );

  test('the server of a picture is asked once for all launches', () async {
    final png = await _png(20, 10);
    answer = (_) => http.Response.bytes(png, 200);
    expect(await shown(launch().at(_bob)), (20, 10));
    expect(await shown(launch().at(_bob)), (20, 10));
    expect(asked, [_bob]);
  });

  test('a large picture shows no larger than an avatar', () async {
    final png = await _png(1600, 800);
    answer = (_) => http.Response.bytes(png, 200);
    expect(await shown(launch().at(_bob)), (800, 400));
    expect(await shown(launch().at(_bob)), (800, 400));
  });

  test('after a week, the next launch shows what the server has now', () async {
    final (before, after) = (await _png(20, 20), await _png(30, 30));
    answer = (_) => http.Response.bytes(before, 200);
    await shown(launch().at(_bob));
    final old = DateTime.now().subtract(const Duration(days: 8));
    await only().setLastModified(old);

    // a server that lost it takes nothing away
    for (final lost in [
      http.Response('gone', 404),
      http.Response('<html>', 200),
    ]) {
      answer = (_) => lost;
      expect(await shown(launch().at(_bob)), (20, 20));
      await pumpEventQueue();
      expect(await only().readAsBytes(), before);
    }

    answer = (_) => http.Response.bytes(after, 200);
    expect(await shown(launch().at(_bob)), (20, 20));
    while (only().lengthSync() != after.length ||
        only().lastModifiedSync().isBefore(old.add(const Duration(days: 1)))) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    asked.clear();
    expect(await shown(launch().at(_bob)), (30, 30));
    expect(asked, isEmpty);
  });

  test('what is not a picture is not kept, and is asked again', () async {
    final png = await _png(20, 20);
    answer = (_) => http.Response('<html>', 200);
    await expectLater(shown(launch().at(_bob)), throwsA(anything));
    expect(folder.listSync(), isEmpty);

    answer = (_) => http.Response.bytes(png, 200);
    expect(await shown(launch().at(_bob)), (20, 20));
    // the disk lost a part of it
    await only().writeAsBytes(png.sublist(0, 20));
    expect(await shown(launch().at(_bob)), (20, 20));
    expect(await only().readAsBytes(), png);
  });

  test('the pictures of those who left go away', () async {
    final png = await _png(20, 20);
    answer = (_) => http.Response.bytes(png, 200);
    final pictures = launch();
    await shown(pictures.at(_bob));
    await shown(pictures.at(_carol));
    expect(folder.listSync(), hasLength(2));

    await pictures.sweep({_carol});
    asked.clear();
    await shown(launch().at(_carol));
    expect(asked, isEmpty);
    await pictures.clear();
    expect(folder.listSync(), isEmpty);
  });
}
