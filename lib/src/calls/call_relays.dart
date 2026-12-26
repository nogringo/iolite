import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:http/http.dart' as http;

import '../chat/chat_service.dart';

/// NIP-98.
const kHttpAuthKind = 27235;

/// A server that carries calls (TURN), as an `RTCIceServer` of WebRTC.
typedef CallRelay = Map<String, dynamic>;

/// Finds who carries the calls of the user, for the devices that do not reach
/// each other and for those that hide their address: the server of one of their
/// message relays. An iolite-server names in its NIP-11 document, as `turn`,
/// the page that gives credentials for some minutes to who signs (NIP-98).
class CallRelays {
  final http.Client client;

  /// For a server to answer.
  final Duration timeout;
  final DateTime Function() _now;

  /// The page of each relay that answered, null when it has none.
  final _pages = <RelayUrl, Uri?>{};
  final _asked = <RelayUrl, Future<Uri?>>{};
  final _given = <(String, Uri), (List<CallRelay>, DateTime)>{};

  /// What is left of the credentials when a call takes them: it has to open its
  /// relays with them.
  static const _margin = Duration(minutes: 1);

  CallRelays(
    this.client, {
    this.timeout = const Duration(seconds: 4),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// Whether one of the message relays of [chat] carries calls, null when it
  /// is not known: some did not answer.
  Future<bool?> isOffered(ChatService chat) async {
    final relays = chat.identityRelays;
    if (relays.isEmpty) return null;
    if (!await _pagesOf(relays).isEmpty) return true;
    return relays.every(_pages.containsKey) ? false : null;
  }

  /// Those that carry a call of [chat] now, none when nobody offers it. The
  /// identity signs for them, unless it did a moment ago.
  Future<List<CallRelay>> of(ChatService chat) async {
    await for (final page in _pagesOf(chat.identityRelays)) {
      try {
        final relays = await _ask(chat.uncachedIdentity, page);
        if (relays.isNotEmpty) return relays;
      } on Exception {
        // the next one may do
      }
    }
    return const [];
  }

  /// In the order they come, so that a relay that is down holds nothing up.
  Stream<Uri> _pagesOf(List<RelayUrl> relays) =>
      Stream.fromFutures(relays.map(_pageOf))
          .where((page) => page != null)
          .cast<Uri>()
          .distinct();

  Future<Uri?> _pageOf(RelayUrl relay) async => _pages.containsKey(relay)
      ? _pages[relay]
      : await (_asked[relay] ??= _askPage(relay));

  Future<Uri?> _askPage(RelayUrl relay) async {
    try {
      final response = await client
          .get(
            Uri.parse(relay.replaceFirst('ws', 'http')),
            headers: {'Accept': 'application/nostr+json'},
          )
          .timeout(timeout);
      if (response.statusCode != 200) return null;
      return _pages[relay] = _pageIn(response.body, isLocal: !_isSafe(relay));
    } on Exception {
      return null;
    } finally {
      _asked.remove(relay)?.ignore();
    }
  }

  static bool _isSafe(RelayUrl relay) => relay.startsWith('wss:');

  static Uri? _pageIn(String document, {required bool isLocal}) {
    final Object? json;
    try {
      json = jsonDecode(document);
    } on FormatException {
      return null;
    }
    final page = switch (json) {
      {'turn': final String page} => Uri.tryParse(page),
      _ => null,
    };
    if (page == null || page.host.isEmpty) return null;
    return page.isScheme('https') || isLocal && page.isScheme('http')
        ? page
        : null;
  }

  Future<List<CallRelay>> _ask(NostrSigner identity, Uri page) async {
    final key = (identity.publicKey, page);
    if (_given[key] case (final relays, final until)
        when _now().isBefore(until)) {
      return relays;
    }
    final signed = await identity.sign(
      Nip01Event(
        pubkey: identity.publicKey,
        kind: kHttpAuthKind,
        tags: [
          ['u', '$page'],
          ['method', 'GET'],
        ],
        content: '',
        createdAt: _now().millisecondsSinceEpoch ~/ 1000,
      ),
    );
    final token = base64.encode(utf8.encode(signed.toJsonString()));
    final response = await client
        .get(page, headers: {'Authorization': 'Nostr $token'})
        .timeout(timeout);
    if (response.statusCode != 200) return const [];
    final json = jsonDecode(response.body);
    final relays = _relaysIn(json);
    if (json case {'ttl': final int seconds}) {
      final until = _now().add(Duration(seconds: seconds) - _margin);
      _given[key] = (relays, until);
    }
    return relays;
  }

  /// Only what WebRTC takes: it refuses the whole call for one it does not.
  static List<CallRelay> _relaysIn(Object? json) => [
    if (json case {'iceServers': final List servers})
      for (final server in servers)
        if (server case {
          'urls': final Object urls,
          'username': final String username,
          'credential': final String credential,
        })
          for (final url in urls is List ? urls : [urls])
            if (url is String && _isRelay.hasMatch(url))
              // one address for each: flutter_webrtc on Linux and Windows
              // reads the last of a list (its issue 2260)
              {
                'urls': [url],
                'username': username,
                'credential': credential,
              },
  ];

  static final _isRelay = RegExp(
    r'^turns?:([\w.-]+|\[[0-9a-fA-F:.]+\])(:\d{1,5})?(\?transport=(udp|tcp))?$',
  );
}

/// flutter_webrtc crashes past that on Linux and Windows (its issue 1364).
const _maxServers = 8;

/// What WebRTC is told of the servers to go through: those [known] to iolite,
/// and those [found] for this call. With [hidesAddress], only those that carry
/// the call, so that the other learns nothing of this device. Null when there
/// is none.
Map<String, dynamic>? iceSettings({
  required List<Map<String, dynamic>> known,
  required List<CallRelay> found,
  required bool hidesAddress,
}) {
  final servers = [
    for (final server in [...found, ...known])
      for (final url in switch (server['urls']) {
        final List urls => urls.cast<String>(),
        final String url => [url],
        _ => const <String>[],
      })
        if (!hidesAddress || url.startsWith('turn'))
          {
            ...server,
            'urls': [url],
          },
  ].take(_maxServers).toList();
  if (hidesAddress && servers.isEmpty) return null;
  return {
    'iceServers': servers,
    'iceTransportPolicy': hidesAddress ? 'relay' : 'all',
  };
}
