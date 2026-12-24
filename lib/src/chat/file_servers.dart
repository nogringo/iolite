import 'dart:async';
import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:http/http.dart' as http;

import '../storage/local_file.dart';
import 'file_transfer.dart';

/// BUD inbox servers: the Blossom servers where someone receives the files
/// others send them, in `server` tags.
const kInboxServersKind = 11708;

const _authorizationKind = 24242;

/// How long a token to read lasts. Without an `x` tag, one serves every file of
/// its server.
const readTokenLifetime = Duration(days: 1);

/// The `Authorization` header of a kind 24242 (BUD-11) that [signer] signs to
/// [verb] on [server] alone, for the file [hash] or, to read, for every file.
Future<String> blossomAuthorization(
  NostrSigner signer, {
  required String verb,
  required String server,
  String? hash,
  Duration lasts = const Duration(minutes: 5),
}) async {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final tags = [
    ['t', verb],
    if (hash != null) ['x', hash],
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

/// What dostr_blossom does not ask a server: a download with a token that names
/// no file, and one of an address that is no Blossom one while it is followed.
class FileServerRequests {
  final http.Client client;

  /// How long a server may send nothing.
  final Duration timeout;

  FileServerRequests(this.client, {this.timeout = const Duration(seconds: 60)});

  /// The file at [url], null when the server has nothing there for whoever
  /// signed [authorization], or for anyone without one, or when it is over
  /// [maxBytes]. Throws when it does not answer, or once [transfer] stopped.
  Future<LocalFile?> download(
    String url, {
    required FileTransfer transfer,
    String? authorization,
    int? maxBytes,
  }) async {
    final request = http.AbortableRequest(
      'GET',
      Uri.parse(url),
      abortTrigger: transfer.stopped,
    );
    if (authorization != null) request.headers['Authorization'] = authorization;
    final response = await client.send(request).timeout(timeout);
    final length = response.contentLength;
    final isTooLarge = maxBytes != null && (length ?? 0) > maxBytes;
    if (response.statusCode != 200 || isTooLarge) {
      unawaited(response.stream.listen(null).cancel());
      if (isTooLarge || const [401, 403, 404].contains(response.statusCode)) {
        return null;
      }
      throw http.ClientException('${response.statusCode}', request.url);
    }
    try {
      return await LocalFile.write(
        response.stream.timeout(timeout),
        maxBytes: maxBytes,
        onWritten: (written) => transfer.moved(written, length),
      );
    } on FileOverLimitException {
      return null;
    }
  }
}
