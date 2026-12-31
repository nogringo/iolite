import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'storage/local_file_io.dart' show deleteEntry;
import 'ui/avatar_picture.dart' show kAvatarSide;

/// The pictures of people, kept on this device so that they show at the next
/// launch without asking their servers. They are in the cache of the app, which
/// the system may empty.
class KeptPictures {
  final Directory folder;
  final http.Client client;

  KeptPictures(this.folder, this.client);

  /// How long a picture is shown without asking its server for a newer one.
  static const _fresh = Duration(days: 7);

  /// A heavier picture shows, and is not kept.
  static const _maxBytes = 10 * 1000 * 1000;

  /// Null where the system gives no folder.
  static Future<KeptPictures?> open(http.Client client) async {
    try {
      final cache = await getApplicationCacheDirectory();
      final folder = Directory(p.join(cache.path, 'pictures'));
      await folder.create(recursive: true);
      return KeptPictures(folder, client);
    } on Exception {
      return null;
    }
  }

  ImageProvider at(String url) => _KeptPicture(this, url);

  File _fileOf(String url) =>
      File(p.join(folder.path, '${sha256.convert(utf8.encode(url))}'));

  /// Deletes those that are at none of [urls].
  Future<void> sweep(Set<String> urls) async {
    final kept = {for (final url in urls) _fileOf(url).path};
    try {
      // at once: a picture written from now on is not one to sweep
      for (final entry in folder.listSync(followLinks: false)) {
        if (!kept.contains(entry.path)) await deleteEntry(entry);
      }
    } on FileSystemException {
      // the system emptied the cache
    }
  }

  Future<void> clear() => sweep(const {});

  Future<ui.Codec> _load(String url, ImageDecoderCallback decode) async {
    final file = _fileOf(url);
    try {
      final bytes = await file.readAsBytes();
      final age = DateTime.now().difference(await file.lastModified());
      final codec = await _decoded(bytes, decode);
      if (age > _fresh) unawaited(_renew(url, decode));
      return codec;
    } on Exception {
      // not kept, or not whole
    }
    final bytes = await _download(url);
    final codec = await _decoded(bytes, decode);
    await _keep(file, bytes);
    return codec;
  }

  /// Has the next launch show what is at [url] now. What is kept stays when its
  /// server no longer gives a picture.
  Future<void> _renew(String url, ImageDecoderCallback decode) async {
    try {
      final bytes = await _download(url);
      (await _decoded(bytes, decode)).dispose();
      await _keep(_fileOf(url), bytes);
    } on Exception {
      // tried again at the next launch
    }
  }

  Future<Uint8List> _download(String url) async {
    final uri = Uri.parse(url);
    final response = await client.get(uri);
    if (response.statusCode != HttpStatus.ok) {
      throw NetworkImageLoadException(
        statusCode: response.statusCode,
        uri: uri,
      );
    }
    return response.bodyBytes;
  }

  Future<void> _keep(File file, Uint8List bytes) async {
    if (bytes.length > _maxBytes) return;
    final part = File('${file.path}.part');
    try {
      await folder.create(recursive: true);
      await part.writeAsBytes(bytes);
      await part.rename(file.path);
    } on FileSystemException {
      await deleteEntry(part);
    }
  }

  /// No larger than an avatar needs: people have photos of 20 megapixels.
  static Future<ui.Codec> _decoded(
    Uint8List bytes,
    ImageDecoderCallback decode,
  ) async => decode(
    await ui.ImmutableBuffer.fromUint8List(bytes),
    getTargetSize: (width, height) {
      final scale = min(1, kAvatarSide / min(width, height));
      return ui.TargetImageSize(
        width: (width * scale).round(),
        height: (height * scale).round(),
      );
    },
  );
}

@immutable
class _KeptPicture extends ImageProvider<_KeptPicture> {
  final KeptPictures pictures;
  final String url;

  const _KeptPicture(this.pictures, this.url);

  @override
  Future<_KeptPicture> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _KeptPicture key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _load(decode),
    scale: 1,
    debugLabel: url,
  );

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    try {
      return await pictures._load(url, decode);
    } catch (_) {
      // or it would never be tried again, as [NetworkImage] does
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is _KeptPicture && other.pictures == pictures && other.url == url;

  @override
  int get hashCode => Object.hash(pictures, url);
}
