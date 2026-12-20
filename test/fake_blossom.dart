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

  /// No server answers, as without a network.
  var isDown = false;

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
  ) async {
    requests.add('${request.method} ${request.url}');
    final bytes = await body.toBytes();
    if (isDown) throw http.ClientException('no network', request.url);
    final server = request.url.origin;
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
    switch ((request.method, path)) {
      case ('PUT', 'upload' || 'mirror') when signer == null:
        return _response(401);
      case ('PUT', 'upload' || 'mirror') when refusing.contains(server):
        return _response(403, reason: 'not on the list');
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
        return _response(200, body: request.method == 'GET' ? blob : null);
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
  }) => http.StreamedResponse(
    Stream.value(body ?? const []),
    status,
    contentLength: body?.length ?? 0,
    headers: {'x-reason': ?reason},
  );
}
