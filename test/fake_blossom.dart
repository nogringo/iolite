import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Blossom servers kept in memory, behind one HTTP client. A server exists
/// once it is in [blobs].
class FakeBlossom {
  /// The blobs of each server, by sha256.
  final blobs = <String, Map<String, Uint8List>>{};

  /// Who uploaded each blob, by sha256.
  final uploaders = <String, String>{};

  /// Who may read each blob uploaded for its readers alone, by server then
  /// by sha256, as the file server of iolite-server does.
  final readers = <String, Map<String, Set<String>>>{};

  /// The kind 24242 of each request that had one.
  final authorizations = <Map<String, Object?>>[];

  /// The servers that take no upload.
  final refusing = <String>{};

  /// The servers that refuse an encrypted file for what it is.
  final picturesOnly = <String>{};

  /// Those that say before an upload whether they would take it.
  final telling = <String>{};

  /// The most each server takes, for those that say it before an upload.
  final maxSizes = <String, int>{};

  /// The most every server takes, for those that say it after an upload.
  int? maxUpload;

  /// No server answers, as without a network.
  var isDown = false;

  /// The servers that do not answer, while the others do.
  final silent = <String>{};

  /// While there is one, an upload or a download waits for it, once its server
  /// has the request.
  Completer<void>? holding;

  /// Where the connection of each of the next downloads drops, in bytes of
  /// what it sends.
  final cuts = <int>[];

  /// The first byte asked of each download that asked for the end of a blob.
  final resumedAt = <int>[];

  /// What was asked of the servers, such as `GET https://one.test/abc`.
  final requests = <String>[];

  late final http.Client client = MockClient.streaming(_answer);

  FakeBlossom(Iterable<String> servers) {
    for (final server in servers) {
      blobs[server] = {};
    }
  }

  Future<http.StreamedResponse> _answer(
    http.BaseRequest request,
    http.ByteStream body,
  ) {
    final answer = _answerTo(request, body);
    final abort = request is http.Abortable ? request.abortTrigger : null;
    if (abort == null) return answer;
    return Future.any([
      answer,
      abort.then((_) => throw http.RequestAbortedException(request.url)),
    ]);
  }

  Future<http.StreamedResponse> _answerTo(
    http.BaseRequest request,
    http.ByteStream body,
  ) async {
    requests.add('${request.method} ${request.url}');
    final bytes = await body.toBytes();
    if (isDown) throw http.ClientException('no network', request.url);
    final server = request.url.origin;
    if (silent.contains(server)) {
      throw http.ClientException('no answer', request.url);
    }
    final stored = blobs[server];
    final path = request.url.pathSegments.join('/');
    if (stored == null) return _response(404);
    final authorization = _authorizationOf(request);
    if (authorization != null) authorizations.add(authorization);
    final signer = authorization?['pubkey'] as String?;
    final tags = [
      for (final tag in authorization?['tags'] as List? ?? const [])
        (tag as List).cast<String>(),
    ];
    String? tag(String name) =>
        tags.where((t) => t.length > 1 && t[0] == name).firstOrNull?[1];
    final pTags = {
      for (final t in tags)
        if (t.length > 1 && t[0] == 'p') t[1],
    };
    final forReaders = readers[server] ??= {};
    final maxSize = maxSizes[server];
    final tells = maxSize != null || telling.contains(server);
    bool isRefused(String? type) =>
        picturesOnly.contains(server) && !(type ?? '').startsWith('image/');
    if (const {'PUT', 'GET'}.contains(request.method)) await holding?.future;
    switch ((request.method, path)) {
      case ('OPTIONS', _):
        const methods = 'OPTIONS, HEAD, PUT';
        return _response(
          tells ? 204 : 404,
          headers: {'allow': methods, 'access-control-allow-methods': methods},
        );
      case ('HEAD', 'upload') when !tells:
        return _response(404);
      case ('HEAD', 'upload') when isRefused(request.headers['X-Content-Type']):
        return _response(415);
      case ('HEAD', 'upload') when signer == null:
        return _response(401);
      case ('HEAD', 'upload'):
        final size = int.parse(request.headers['X-Content-Length']!);
        return maxSize != null && size > maxSize
            ? _response(413, reason: 'It is over 25 MB')
            : _response(200);
      case ('PUT', 'upload' || 'mirror') when signer == null:
        return _response(401);
      case ('PUT', 'upload' || 'mirror') when refusing.contains(server):
        return _response(403, reason: 'not on the list');
      case ('PUT', 'upload') when isRefused(request.headers['Content-Type']):
        return _response(415);
      case ('PUT', 'upload') when bytes.length > (maxUpload ?? bytes.length):
        return _response(413);
      case ('PUT', 'upload'):
        final hash = sha256.convert(bytes).toString();
        final isOpen =
            stored.containsKey(hash) && !forReaders.containsKey(hash);
        if (pTags.isEmpty || isOpen) {
          forReaders.remove(hash);
        } else {
          (forReaders[hash] ??= {}).addAll(pTags);
        }
        return _keep(server, bytes, signer!);
      case ('PUT', 'mirror'):
        final url = (jsonDecode(utf8.decode(bytes)) as Map)['url'] as String;
        final source = Uri.parse(url);
        final blob = blobs[source.origin]?[source.pathSegments.last];
        return blob == null ? _response(404) : _keep(server, blob, signer!);
      case ('GET' || 'HEAD', _):
        final blob = stored[path];
        if (blob == null) return _response(404);
        if (forReaders[path] case final allowed?) {
          final isReader =
              tag('t') == 'get' &&
              allowed.contains(signer) &&
              (tag('x') == null || tag('x') == path);
          if (!isReader) return _response(404);
        }
        if (request.method == 'HEAD') return _response(200);
        final range = RegExp(r'^bytes=(\d+)-$')
            .firstMatch(request.headers['Range'] ?? '');
        if (range == null) return _cutShort(_response(200, body: blob));
        final from = int.parse(range[1]!);
        resumedAt.add(from);
        if (from >= blob.length) return _response(416);
        return _cutShort(
          _response(
            206,
            body: Uint8List.sublistView(blob, from),
            headers: {
              'content-range': 'bytes $from-${blob.length - 1}/${blob.length}',
            },
          ),
        );
      case ('DELETE', _):
        if (signer == null) return _response(401);
        if (forReaders[path] case final allowed?) {
          if (!allowed.remove(signer)) return _response(404);
          if (allowed.isEmpty) {
            forReaders.remove(path);
            stored.remove(path);
          }
          return _response(200);
        }
        if (uploaders[path] != signer) return _response(403);
        return _response(stored.remove(path) == null ? 404 : 200);
    }
    return _response(404);
  }

  http.StreamedResponse _cutShort(http.StreamedResponse response) {
    if (cuts.isEmpty) return response;
    final at = cuts.removeAt(0);
    Stream<List<int>> body() async* {
      yield (await response.stream.toBytes()).sublist(0, at);
      throw http.ClientException('Connection closed');
    }

    return http.StreamedResponse(
      body(),
      response.statusCode,
      contentLength: response.contentLength,
      headers: response.headers,
    );
  }

  http.StreamedResponse _keep(String server, Uint8List blob, String signer) {
    final hash = sha256.convert(blob).toString();
    blobs[server]![hash] = blob;
    uploaders[hash] = signer;
    return _response(
      200,
      body: utf8.encode(
        jsonEncode({
          'url': '$server/$hash',
          'sha256': hash,
          'size': blob.length,
          'type': 'application/octet-stream',
          'uploaded': DateTime.now().millisecondsSinceEpoch ~/ 1000,
        }),
      ),
    );
  }

  /// The kind 24242 event a request carries.
  static Map<String, Object?>? _authorizationOf(http.BaseRequest request) {
    final header = request.headers['Authorization'];
    if (header == null || !header.startsWith('Nostr ')) return null;
    final encoded = base64.normalize(header.substring(6).trim());
    final event = jsonDecode(utf8.decode(base64.decode(encoded)));
    return (event as Map).cast<String, Object?>();
  }

  static http.StreamedResponse _response(
    int status, {
    List<int>? body,
    String? reason,
    Map<String, String> headers = const {},
  }) => http.StreamedResponse(
    Stream.value(body ?? const []),
    status,
    contentLength: body?.length ?? 0,
    headers: {...headers, 'x-reason': ?reason},
  );
}
