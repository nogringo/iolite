import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;

/// What a web page says of itself to the apps that link to it (Open Graph), or
/// the image or the video an address leads straight to.
class LinkPreview {
  /// The name of the site, or its domain when it gives none.
  final String site;
  final String? title;
  final String? description;
  final Uri? imageUrl;
  final Uint8List? image;
  final ui.Size? imageSize;

  /// The type of the image or of the video, null for a page.
  final String? mimeType;

  /// What the image or the video weighs, when its site says it.
  final int? bytes;

  const LinkPreview({
    required this.site,
    this.title,
    this.description,
    this.imageUrl,
    this.image,
    this.imageSize,
    this.mimeType,
    this.bytes,
  });

  bool get isFile => mimeType != null;
  bool get isVideo => mimeType?.startsWith('video/') ?? false;

  /// Whether the image spans the preview, rather than sitting beside its
  /// text: a logo or a square photo would take the whole bubble.
  bool get hasBanner => switch (imageSize) {
    final size? => size.width >= 400 && size.width / size.height >= 1.3,
    null => false,
  };
}

/// What the head of [page] says of it. Null when it gives neither a title nor
/// a description.
LinkPreview? previewIn(String document, Uri page) {
  final parsed = html.parse(document);
  final meta = <String, String>{};
  for (final tag in parsed.querySelectorAll('meta')) {
    final key = tag.attributes['property'] ?? tag.attributes['name'];
    final content = tag.attributes['content'];
    if (key == null || content == null) continue;
    meta.putIfAbsent(key.trim().toLowerCase(), () => content);
  }
  String? first(List<String> keys) =>
      keys.map((key) => _cleaned(meta[key])).nonNulls.firstOrNull;

  final title =
      first(['og:title', 'twitter:title']) ??
      _cleaned(parsed.head?.querySelector('title')?.text);
  final description = first([
    'og:description',
    'twitter:description',
    'description',
  ]);
  if (title == null && description == null) return null;
  final image = first([
    'og:image:secure_url',
    'og:image',
    'og:image:url',
    'twitter:image',
    'twitter:image:src',
  ]);
  final imageUrl = image == null ? null : Uri.tryParse(image);
  return LinkPreview(
    site: first(['og:site_name']) ?? _siteOf(page),
    title: title,
    description: description,
    imageUrl: imageUrl == null ? null : page.resolveUri(imageUrl),
  );
}

final _www = RegExp(r'^www\.');

String _siteOf(Uri page) => page.host.replaceFirst(_www, '');

String? _cleaned(String? text) {
  final cleaned = text?.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (cleaned == null || cleaned.isEmpty) return null;
  return cleaned.length > 300 ? '${cleaned.substring(0, 300)}...' : cleaned;
}

/// The names that only this device or its network know.
const _localEndings = {'', 'local', 'localhost', 'internal', 'lan', 'arpa'};
final _numbers = RegExp(r'^(\d+|0x[0-9a-f]*)$', caseSensitive: false);

/// Whether [url] is on the internet, and not on this device or its network,
/// where a message should not send it unasked.
bool isOnTheInternet(Uri url) {
  if (url.scheme != 'https' && url.scheme != 'http') return false;
  final host = url.host.toLowerCase();
  // an address in numbers ends with one, and an IPv6 one has colons
  final last = host.split('.').last;
  return host.contains('.') &&
      !host.contains(':') &&
      !_localEndings.contains(last) &&
      !_numbers.hasMatch(last);
}

typedef _Image = ({Uint8List bytes, ui.Size size});

class _Fetch {
  late final Future<LinkPreview?> future;
  LinkPreview? preview;
}

/// The previews of the pages, the images and the videos messages name, from
/// their sites, which learn the address of the device.
class LinkPreviews {
  final http.Client client;
  final Duration timeout;

  LinkPreviews(this.client, {this.timeout = const Duration(seconds: 10)});

  static const _kept = 50;
  // the tags of a YouTube page come after 800 KB of scripts
  static const _pageLimit = 2 * 1024 * 1024;
  static const _imageLimit = 2 * 1024 * 1024;

  final _fetches = <Uri, _Fetch>{};

  /// The preview of [page], null when it has none or its site did not answer.
  /// The site is asked again only once [_kept] other pages pushed it out.
  Future<LinkPreview?> of(Uri page) {
    var fetch = _fetches.remove(page);
    if (fetch == null) {
      final started = fetch = _Fetch();
      started.future = _fetch(page).then((found) => started.preview = found);
      if (_fetches.length >= _kept) _fetches.remove(_fetches.keys.first);
    }
    return (_fetches[page] = fetch).future;
  }

  /// The preview of [page], if its site already gave it.
  LinkPreview? known(Uri page) => _fetches[page]?.preview;

  Future<LinkPreview?> _fetch(Uri page) async {
    final abort = Completer<void>();
    final timer = Timer(timeout, abort.complete);
    try {
      final (at, response) = await _get(
        page,
        'text/html, image/*;q=0.9, video/*;q=0.9',
        abort.future,
      );
      if (_isOk(response, 'image/') || _isOk(response, 'video/')) {
        return await _file(at, response);
      }
      if (!_isOk(response, 'text/html') &&
          !_isOk(response, 'application/xhtml')) {
        await response.stream.listen(null).cancel();
        return null;
      }
      final bytes = await _read(response, _pageLimit, untilHeadEnds: true);
      final preview = previewIn(_decoded(bytes, response), at);
      final imageUrl = preview?.imageUrl;
      if (preview == null || imageUrl == null) return preview;
      final image = await _image(imageUrl, abort.future);
      return image == null
          ? preview
          : LinkPreview(
              site: preview.site,
              title: preview.title,
              description: preview.description,
              imageUrl: imageUrl,
              image: image.bytes,
              imageSize: image.size,
            );
    } on Exception {
      return null;
    } finally {
      timer.cancel();
    }
  }

  Future<LinkPreview> _file(Uri at, http.StreamedResponse response) async {
    final length = response.contentLength;
    final image = await _imageIn(response);
    return LinkPreview(
      site: _siteOf(at),
      mimeType: response.headers['content-type']!
          .split(';')
          .first
          .trim()
          .toLowerCase(),
      bytes: image?.bytes.length ?? length,
      image: image?.bytes,
      imageSize: image?.size,
    );
  }

  Future<_Image?> _image(Uri url, Future<void> abort) async {
    try {
      final (_, response) = await _get(url, 'image/*', abort);
      return await _imageIn(response);
    } on Exception {
      return null;
    }
  }

  /// Null when [response] brings no image, or one too large or that Flutter
  /// does not draw.
  static Future<_Image?> _imageIn(http.StreamedResponse response) async {
    try {
      // drawn by no codec of Flutter
      if (!_isOk(response, 'image/') || _isOk(response, 'image/svg')) {
        await response.stream.listen(null).cancel();
        return null;
      }
      final bytes = await _read(response, _imageLimit);
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      final size = ui.Size(
        descriptor.width.toDouble(),
        descriptor.height.toDouble(),
      );
      descriptor.dispose();
      buffer.dispose();
      return size.isEmpty ? null : (bytes: bytes, size: size);
    } on Exception {
      return null;
    }
  }

  /// Follows the redirects itself, so none leads off the internet.
  Future<(Uri, http.StreamedResponse)> _get(
    Uri url,
    String accept,
    Future<void> abort,
  ) async {
    var at = url;
    for (var hop = 0; hop < 5; hop++) {
      if (!isOnTheInternet(at)) throw http.ClientException('not fetched', at);
      final request = http.AbortableRequest('GET', at, abortTrigger: abort)
        ..followRedirects = false
        ..headers['accept'] = accept;
      final response = await client.send(request);
      final location = response.headers['location'];
      if (response.statusCode ~/ 100 != 3 || location == null) {
        return (at, response);
      }
      await response.stream.listen(null).cancel();
      // nostr.build leads a file it no longer has to the picture of an animal
      if (response.headers['x-status'] == '404') {
        throw http.ClientException('not found', at);
      }
      at = at.resolve(location);
    }
    throw http.ClientException('too many redirects', url);
  }

  static bool _isOk(http.StreamedResponse response, String type) =>
      response.statusCode ~/ 100 == 2 &&
      (response.headers['content-type'] ?? '').toLowerCase().startsWith(type);

  /// At most [limit] bytes of [response]: a page past it is cut, an image is
  /// refused.
  static Future<Uint8List> _read(
    http.StreamedResponse response,
    int limit, {
    bool untilHeadEnds = false,
  }) async {
    if ((response.contentLength ?? 0) > limit && !untilHeadEnds) {
      await response.stream.listen(null).cancel();
      throw http.ClientException('too large', response.request?.url);
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      bytes.add(chunk);
      if (untilHeadEnds &&
          latin1.decode(chunk).toLowerCase().contains('</head>')) {
        break;
      }
      if (bytes.length > limit) {
        if (untilHeadEnds) break;
        throw http.ClientException('too large', response.request?.url);
      }
    }
    return bytes.takeBytes();
  }

  static final _charset = RegExp(
    r'''charset\s*=\s*["']?([\w-]+)''',
    caseSensitive: false,
  );

  static String _decoded(Uint8List bytes, http.StreamedResponse response) {
    final charset =
        _charset.firstMatch(response.headers['content-type'] ?? '')?[1] ??
        // a page says it within its first 1024 bytes
        _charset.firstMatch(latin1.decode(bytes.take(1024).toList()))?[1];
    return switch (charset?.toLowerCase()) {
      'iso-8859-1' || 'latin1' || 'windows-1252' => latin1.decode(bytes),
      _ => utf8.decode(bytes, allowMalformed: true),
    };
  }
}
