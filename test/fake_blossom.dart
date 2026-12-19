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
    final signer = _signerOf(request);
    switch ((request.method, path)) {
      case ('PUT', 'upload' || 'mirror') when signer == null:
        return _response(401);
      case ('PUT', 'upload' || 'mirror') when refusing.contains(server):
        return _response(403, reason: 'not on the list');
      case ('PUT', 'upload'):
        return _keep(server, bytes, signer!);
      case ('PUT', 'mirror'):
        final url = (jsonDecode(utf8.decode(bytes)) as Map)['url'] as String;
        final source = Uri.parse(url);
        final blob = blobs[source.origin]?[source.pathSegments.last];
        return blob == null ? _response(404) : _keep(server, blob, signer!);
      case ('GET' || 'HEAD', _):
        final blob = stored[path];
        if (blob == null) return _response(404);
        return _response(200, body: request.method == 'GET' ? blob : null);
      case ('DELETE', _):
        if (signer == null) return _response(401);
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

  /// The pubkey of the kind 24242 event a request carries.
  static String? _signerOf(http.BaseRequest request) {
    final header = request.headers['Authorization'];
    if (header == null || !header.startsWith('Nostr ')) return null;
    final event = jsonDecode(utf8.decode(base64.decode(header.substring(6))));
    return (event as Map)['pubkey'] as String?;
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
