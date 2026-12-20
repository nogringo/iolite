import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:http/http.dart' as http;

/// BUD inbox servers: the Blossom servers where someone receives the files
/// others send them, in `server` tags.
const kInboxServersKind = 11708;

const _authorizationKind = 24242;

/// How long a token to read lasts. Without an `x` tag, one serves every file of
/// its server.
const readTokenLifetime = Duration(days: 1);

/// The `Authorization` header of a kind 24242 (BUD-11) that [signer] signs to
/// [verb] on [server] alone, for the file [hash] or, to read, for every file.
/// An upload with [readers] is for them alone (BUD inbox servers).
Future<String> blossomAuthorization(
  NostrSigner signer, {
  required String verb,
  required String server,
  String? hash,
  Iterable<String> readers = const [],
  Duration lasts = const Duration(minutes: 5),
}) async {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final tags = [
    ['t', verb],
    if (hash != null) ['x', hash],
    for (final reader in readers) ['p', reader],
    ['server', Uri.parse(server).host],
    ['expiration', '${now + lasts.inSeconds}'],
  ];
  final unsigned = Nip01Event(
    pubkey: signer.publicKey,
    kind: _authorizationKind,
    tags: tags,
    content: verb,
    createdAt: now,
  );
  final event = await signer.sign(_alignedForBase64(unsigned));
  // without padding as BUD-11 asks, and the same as padded base64 for older
  // servers
  return 'Nostr ${base64Url.encode(utf8.encode(event.toJsonString()))}';
}

/// [event] with up to two spaces after its content, so that the JSON of the
/// signed event is a multiple of 3 bytes.
Nip01Event _alignedForBase64(Nip01Event event) {
  final signed = event.copyWith(sig: '0' * 128).toJsonString();
  final missing = (3 - utf8.encode(signed).length % 3) % 3;
  return event.copyWith(content: event.content + ' ' * missing);
}

/// What dostr_blossom does not ask a server: an upload that names its
/// readers, and a download with a token that no file names.
class FileServerRequests {
  final http.Client client;
  final Duration timeout;

  FileServerRequests(this.client, {this.timeout = const Duration(seconds: 60)});

  /// Puts [data], whose sha256 is [hash], on [server].
  Future<BlobUploadResult> upload(
    String server,
    Uint8List data, {
    required String hash,
    required String authorization,
  }) async {
    final serverUrl = BlossomServerUrl.parse(server);
    try {
      final response = await client
          .put(
            Uri.parse('$serverUrl/upload'),
            headers: {
              'Authorization': authorization,
              'Content-Type': 'application/octet-stream',
              'X-SHA-256': hash,
            },
            body: data,
          )
          .timeout(timeout);
      final reason = response.headers['x-reason'];
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return BlobUploadResult(
          serverUrl: serverUrl,
          success: false,
          statusCode: response.statusCode,
          reason: reason,
        );
      }
      final descriptor = _descriptorIn(response.body);
      return BlobUploadResult(
        serverUrl: serverUrl,
        success: descriptor?.sha256 == hash,
        descriptor: descriptor,
        statusCode: response.statusCode,
        reason: reason ?? (descriptor == null ? 'no blob descriptor' : null),
      );
    } on Exception catch (e) {
      return BlobUploadResult(
        serverUrl: serverUrl,
        success: false,
        error: '$e',
      );
    }
  }

  static BlobDescriptor? _descriptorIn(String body) {
    try {
      return BlobDescriptor.fromJson(jsonDecode(body) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  /// The bytes at [url], null when the server has nothing there for whoever
  /// signed [authorization]. Throws when it does not answer.
  Future<Uint8List?> download(
    String url, {
    required String authorization,
    required int maxBytes,
  }) async {
    final request = http.Request('GET', Uri.parse(url))
      ..headers['Authorization'] = authorization;
    final response = await client.send(request).timeout(timeout);
    if (response.statusCode != 200) {
      unawaited(response.stream.drain<void>());
      if (const [401, 403, 404].contains(response.statusCode)) return null;
      throw http.ClientException('${response.statusCode}', request.url);
    }
    if ((response.contentLength ?? 0) > maxBytes) {
      unawaited(response.stream.drain<void>());
      return null;
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(timeout)) {
      bytes.add(chunk);
      if (bytes.length > maxBytes) return null;
    }
    return bytes.takeBytes();
  }
}
