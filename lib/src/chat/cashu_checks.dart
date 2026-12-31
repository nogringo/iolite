import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../cashu_tokens.dart';
import '../link_previews.dart' show isOnTheInternet;
import 'chat_store.dart';

enum CashuStatus {
  checking,
  unclaimed,

  /// Some of its proofs are spent, and no wallet takes the token whole.
  partlyClaimed,

  /// A payment that may still fail holds it.
  pending,
  claimed,

  /// The mint did not tell.
  unanswered,
}

/// What is known of a token, and since when: null for what an earlier launch
/// found.
typedef CashuCheck = ({CashuStatus status, DateTime? at});

/// Asks the mints whether Cashu tokens were claimed (NUT-07), and only when the
/// user wants to know: a mint learns the address of the device, and may tie who
/// sent the token to who reads it.
class CashuChecks {
  final http.Client client;
  final ChatStore store;

  /// What [of] gives may have changed.
  final void Function() onChanged;

  /// Completes when what is under way should stop.
  final Future<void> closed;
  final Duration timeout;

  final _checks = <String, CashuCheck>{};
  final _claimed = <String>{};

  CashuChecks({
    required this.client,
    required this.store,
    required this.onChanged,
    required this.closed,
    this.timeout = const Duration(seconds: 15),
  });

  static const _answerLimit = 1024 * 1024;

  Future<void> open() async => _claimed.addAll(await store.claimedTokens());

  /// Whether the mint of [token] can be asked. Never one on this device or its
  /// network, where a message should not send it.
  static bool canCheck(CashuToken token) =>
      token.secrets.isNotEmpty && isOnTheInternet(token.mint);

  /// Null when nobody asked.
  CashuCheck? of(CashuToken token) =>
      _checks[token.encoded] ??
      (_claimed.isNotEmpty && _claimed.contains(_idOf(token))
          ? (status: .claimed, at: null)
          : null);

  Future<void> check(CashuToken token) async {
    if (of(token)?.status case .checking || .claimed) return;
    _note(token, .checking);
    CashuStatus status;
    try {
      status = await _ask(token);
    } on Exception {
      status = .unanswered;
    }
    if (status == .claimed && _claimed.add(_idOf(token))) {
      await store.putClaimedToken(_idOf(token));
    }
    _note(token, status);
  }

  void _note(CashuToken token, CashuStatus status) {
    _checks[token.encoded] = (status: status, at: DateTime.now());
    onChanged();
  }

  /// The token itself is money: what is kept does not give it back.
  static String _idOf(CashuToken token) =>
      '${sha256.convert(utf8.encode(token.encoded))}';

  Future<CashuStatus> _ask(CashuToken token) async {
    final points = {for (final secret in token.secrets) cashuPointOf(secret)};
    final tooLate = Completer<void>();
    final patience = Timer(timeout, tooLate.complete);
    try {
      final request =
          http.AbortableRequest(
              'POST',
              _pageOf(token.mint),
              abortTrigger: Future.any([closed, tooLate.future]),
            )
            // one could lead off the internet
            ..followRedirects = false
            ..headers['content-type'] = 'application/json'
            ..bodyBytes = utf8.encode(jsonEncode({'Ys': points.toList()}));
      final response = await client.send(request);
      if (response.statusCode != 200) {
        await response.stream.listen(null).cancel();
        throw http.ClientException('${response.statusCode}', request.url);
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        bytes.add(chunk);
        if (bytes.length > _answerLimit) {
          throw http.ClientException('too large', request.url);
        }
      }
      return _statusIn(jsonDecode(utf8.decode(bytes.takeBytes())), points);
    } finally {
      patience.cancel();
    }
  }

  static Uri _pageOf(Uri mint) => Uri(
    scheme: mint.scheme,
    host: mint.host,
    port: mint.hasPort ? mint.port : null,
    pathSegments: [
      ...mint.pathSegments.where((segment) => segment.isNotEmpty),
      'v1',
      'checkstate',
    ],
  );

  static CashuStatus _statusIn(Object? answer, Set<String> points) {
    final states = {
      if (answer case {'states': final List<dynamic> states})
        for (final state in states)
          if (state case {'Y': final String point, 'state': final String name})
            point.toLowerCase(): name,
    };
    final found = {for (final point in points) states[point]};
    if (!found.every(const {'UNSPENT', 'PENDING', 'SPENT'}.contains)) {
      throw const FormatException('not the state of each proof');
    }
    if (found.contains('PENDING')) return .pending;
    if (!found.contains('SPENT')) return .unclaimed;
    return found.length == 1 ? .claimed : .partlyClaimed;
  }
}

final _prime = (BigInt.one << 256) - BigInt.from(0x1000003d1);
final _half = (_prime - BigInt.one) >> 1;
final _seven = BigInt.from(7);
final _domain = ascii.encode('Secp256k1_HashToCurve_Cashu_');

/// The point by which a mint knows the proof of [secret]: `hash_to_curve` of
/// the NUT-00, for the keysets before the version 3.
String cashuPointOf(String secret) {
  final message = sha256.convert([..._domain, ...utf8.encode(secret)]).bytes;
  for (var counter = 0; ; counter++) {
    final tail = ByteData(4)..setUint32(0, counter, Endian.little);
    final x = '${sha256.convert([...message, ...tail.buffer.asUint8List()])}';
    if (_isOnCurve(BigInt.parse(x, radix: 16))) return '02$x';
  }
}

/// Whether secp256k1 has a point at [x]: x^3 + 7 is then a square.
bool _isOnCurve(BigInt x) =>
    x < _prime &&
    ((x * x * x + _seven) % _prime).modPow(_half, _prime) == BigInt.one;
