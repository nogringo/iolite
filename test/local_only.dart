import 'dart:io';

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
