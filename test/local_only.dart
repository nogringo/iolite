import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Opens sockets to this machine only. The fetchers also ask the indexers of
/// the internet, and a handshake with one of them can outlive the test.
class LocalOnly extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory = (uri, _, _) =>
            uri.host == 'localhost' ||
                (InternetAddress.tryParse(uri.host)?.isLoopback ?? false)
            ? Socket.startConnect(uri.host, uri.port)
            : Future.error(SocketException('${uri.host} is not this machine'));
}

/// Waits for the sockets closed at the end of a test, whose timers run on the
/// clock of the test and whose peers answer on the real one.
Future<void> letSocketsClose(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(seconds: 3));
  }
}
