import 'dart:async';
import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:http/http.dart' as http;

import '../storage/local_file.dart';
import 'file_transfer.dart';

/// BUD inbox servers: the Blossom servers where someone receives the files
/// others send them, in `server` tags.
const kInboxServersKind = 11708;

/// BUD-11.
const kFileAuthorizationKind = 24242;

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
    kind: kFileAuthorizationKind,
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

/// What came of a file before its download was cut: the next one goes on from
/// there, from any address that has the same file.
class CutDownload {
  LocalFile? _file;

  int get length => _file?.length ?? 0;

  /// What it takes in memory.
  int get inMemory => _file?.inMemory ?? 0;

  /// Keeps [file], unless there is more of it already.
  void keep(LocalFile file) {
    final left = file.length > length ? _file : file;
    if (!identical(left, file)) _file = file;
    if (left != null) unawaited(left.discard());
  }

  /// Keeps what [other] has when it is more, and leaves it nothing.
  void takeOver(CutDownload other) {
    if (other._take() case final file?) keep(file);
  }

  LocalFile? _take() {
    final file = _file;
    _file = null;
    return file;
  }

  Future<void> discard() async => _take()?.discard();
}

/// What dostr_blossom does not ask a server: a download with a token that names
/// no file, one of an address that is no Blossom one while it is followed, and
/// the rest of one that was cut.
class FileServerRequests {
  final http.Client client;

  /// How long a server may send nothing.
  final Duration timeout;

  FileServerRequests(this.client, {this.timeout = const Duration(seconds: 60)});

  /// The file at [url], null when the server has nothing there for whoever
  /// signed [authorization], or for anyone without one, or when it is over
  /// [maxBytes]. Throws when it does not answer, or once [transfer] stopped.
  ///
  /// It goes on from [cut], and leaves there what came when it is cut again.
  Future<LocalFile?> download(
    String url, {
    required FileTransfer transfer,
    String? authorization,
    int? maxBytes,
    CutDownload? cut,
  }) async {
    Future<http.StreamedResponse> ask({int from = 0}) {
      final request = http.AbortableRequest(
        'GET',
        Uri.parse(url),
        abortTrigger: transfer.stopped,
      );
      if (authorization != null) {
        request.headers['Authorization'] = authorization;
      }
      if (from > 0) request.headers['Range'] = 'bytes=$from-';
      return client.send(request).timeout(timeout);
    }

    final from = cut?.length ?? 0;
    http.StreamedResponse? rest;
    if (from > 0) {
      try {
        rest = await ask(from: from);
      } on http.ClientException {
        // a browser asks the server whether it takes a range, and it may not
        if (transfer.isStopped) rethrow;
      }
      if (rest != null && !_goesOnFrom(from, rest)) {
        _drop(rest);
        rest = null;
      }
    }
    final response = rest ?? await ask();
    final isRest = rest?.statusCode == 206;
    final length = switch (response.contentLength) {
      final length? when isRest => from + length,
      final length => length,
    };
    final isTooLarge = maxBytes != null && (length ?? 0) > maxBytes;
    if (response.statusCode != 200 && !isRest || isTooLarge) {
      _drop(response);
      if (isTooLarge || const [401, 403, 404].contains(response.statusCode)) {
        return null;
      }
      throw http.ClientException('${response.statusCode}', Uri.parse(url));
    }
    try {
      return await LocalFile.write(
        response.stream.timeout(timeout),
        after: isRest ? cut!._take() : null,
        maxBytes: maxBytes,
        onWritten: (written) => transfer.moved(written, length),
        onCut: cut?.keep,
      );
    } on FileOverLimitException {
      return null;
    }
  }

  /// Whether the server gives the file at [url] to anyone. Throws when it does
  /// not say, or once [transfer] stopped.
  Future<bool> has(String url, {required FileTransfer transfer}) async {
    final request = http.AbortableRequest(
      'GET',
      Uri.parse(url),
      abortTrigger: transfer.stopped,
    );
    // one byte of it: a server may still answer a HEAD for a file it lost
    request.headers['Range'] = 'bytes=0-0';
    final response = await client.send(request).timeout(timeout);
    _drop(response);
    return switch (response.statusCode) {
      200 || 206 => true,
      408 || 429 || >= 500 => throw http.ClientException(
        '${response.statusCode}',
        request.url,
      ),
      _ => false,
    };
  }

  /// Whether [response] can be used, to a request for what comes after [from]:
  /// a server may also send the whole file, or have less than that.
  static bool _goesOnFrom(int from, http.StreamedResponse response) {
    if (response.statusCode != 206) return response.statusCode != 416;
    // a browser may hide it, and the hash of the file tells anyway
    final range = response.headers['content-range'];
    return range == null || range.startsWith('bytes $from-');
  }

  static void _drop(http.StreamedResponse response) =>
      unawaited(response.stream.listen(null).cancel());
}
