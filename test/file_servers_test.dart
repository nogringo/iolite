import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/chat/file_servers.dart';
import 'package:iolite/src/chat/file_transfer.dart';
import 'package:iolite/src/storage/local_file.dart';

const _url = 'https://files.test/abc';

void main() {
  final whole = Uint8List.fromList(List.generate(3000, (i) => i % 251));

  /// What [answer] gives of a file whose first 1000 bytes came, and the ranges
  /// it was asked for.
  Future<(Uint8List?, List<String?>, CutDownload)> resumed(
    Future<http.StreamedResponse> Function(String? range) answer, {
    int? maxBytes,
  }) async {
    final ranges = <String?>[];
    final requests = FileServerRequests(
      MockClient.streaming((request, _) {
        ranges.add(request.headers['Range']);
        return answer(request.headers['Range']);
      }),
    );
    final cut = CutDownload()
      ..keep(await LocalFile.of(Uint8List.sublistView(whole, 0, 1000)));
    final file = await requests.download(
      _url,
      transfer: FileTransfer(),
      maxBytes: maxBytes,
      cut: cut,
    );
    final bytes = await file?.read();
    await file?.discard();
    return (bytes, ranges, cut);
  }

  http.StreamedResponse response(
    int status, [
    List<int> body = const [],
    Map<String, String> headers = const {},
  ]) => http.StreamedResponse(
    Stream.value(body),
    status,
    contentLength: body.length,
    headers: headers,
  );

  test('the rest of a file that was cut follows what came', () async {
    // the second as a browser hides the header
    for (final headers in [
      {'content-range': 'bytes 1000-2999/3000'},
      <String, String>{},
    ]) {
      final (bytes, ranges, cut) = await resumed(
        (_) async => response(206, whole.sublist(1000), headers),
      );
      expect(bytes, whole);
      expect(ranges, ['bytes=1000-']);
      expect(cut.length, 0);
    }
  });

  test('a server that sends the whole file again is not asked twice', () async {
    final (bytes, ranges, cut) = await resumed(
      (_) async => response(200, whole),
    );
    expect(bytes, whole);
    expect(ranges, hasLength(1));
    await cut.discard();
  });

  test('a server that has no such rest is asked for the whole file', () async {
    for (final refusal in [
      () async => response(416),
      () async =>
          response(206, whole.sublist(5), {'content-range': 'bytes 5-9/10'}),
      // as a browser says that the server takes no such header
      () async => throw http.ClientException('Failed to fetch'),
    ]) {
      final (bytes, ranges, cut) = await resumed(
        (range) =>
            range == null ? Future.value(response(200, whole)) : refusal(),
      );
      expect(bytes, whole);
      expect(ranges, ['bytes=1000-', null]);
      await cut.discard();
    }
  });

  test('the limit counts what came before the cut', () async {
    final (bytes, _, _) = await resumed(
      (_) async => response(206, whole.sublist(1000)),
      maxBytes: 2999,
    );
    expect(bytes, isNull);
  });

  test('the longest part that came is kept', () async {
    Future<LocalFile> part(int length) =>
        LocalFile.of(Uint8List.sublistView(whole, 0, length));

    final cut = CutDownload()..keep(await part(100));
    cut.keep(await part(50));
    expect(cut.length, 100);
    final other = CutDownload()..keep(await part(200));
    cut.takeOver(other);
    expect((cut.length, other.length), (200, 0));
    await cut.discard();
    expect(cut.length, 0);
  });
}
