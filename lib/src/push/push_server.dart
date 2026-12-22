import 'dart:convert';

import 'package:http/http.dart' as http;

import 'push_device.dart';

/// Turns the calls of the relays into pushes for this device, see
/// https://github.com/nogringo/nostr-push-server. It is told neither the
/// identity nor the relays.
class PushServer {
  static const _timeout = Duration(seconds: 15);

  /// Without a last slash.
  final String url;
  final http.Client client;

  PushServer(this.url, {http.Client? client})
    : client = client ?? http.Client();

  /// The key the distributor checks the sender of the pushes with. Throws an
  /// [http.ClientException] when the server does not give it.
  Future<String> vapidKey() async {
    final response = await _ask(() => client.get(Uri.parse('$url/v1/info')));
    try {
      if (jsonDecode(response.body) case {'vapid': final String key}) {
        return key;
      }
    } on FormatException {
      // not such a server
    }
    throw http.ClientException('$url is not a push server');
  }

  /// Asks for a callback that leads to [endpoint]. For Web Push it comes as a
  /// push, so that only who reads the messages of an endpoint can have one, and
  /// this gives null. An Apple device gets it here: iOS may hold a background
  /// notification for long.
  Future<String?> subscribe(PushEndpoint endpoint) async {
    final response = await _ask(
      () => client.post(
        Uri.parse('$url/v1/subscriptions'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(switch (endpoint) {
          WebPushEndpoint(:final url, :final p256dh, :final auth) => {
            'endpoint': url,
            'p256dh': p256dh,
            'auth': auth,
          },
          ApnsEndpoint() => endpoint.toJson(),
        }),
      ),
    );
    try {
      if (jsonDecode(response.body) case {'callback': final String callback}) {
        return callback;
      }
    } on FormatException {
      // no body: the callback comes as a push
    }
    return null;
  }

  bool gave(String callback) => callback.startsWith('$url/');

  /// Whether [callback] still leads somewhere, null when the server does not
  /// say.
  Future<bool?> knows(String callback) async {
    final uri = Uri.parse(callback);
    try {
      final response = await client
          .get(uri.replace(queryParameters: {'challenge': 'iolite'}))
          .timeout(_timeout);
      if (response.statusCode == 404) return false;
      return response.statusCode == 200 && response.body == 'iolite'
          ? true
          : null;
    } on Exception {
      return null;
    }
  }

  Future<http.Response> _ask(Future<http.Response> Function() request) async {
    final response = await request().timeout(
      _timeout,
      onTimeout: () => throw http.ClientException('$url did not answer'),
    );
    if (response.statusCode ~/ 100 == 2) return response;
    throw http.ClientException(
      '$url answered ${response.statusCode} ${response.body}'.trim(),
    );
  }
}
