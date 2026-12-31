import 'dart:convert';

import 'package:cbor/cbor.dart';

typedef _Proof = ({int amount, Object? secret, bool isOnSecp256k1});

/// What a Cashu token (NUT-00) says of itself. Only its mint knows whether it
/// was already claimed.
class CashuToken {
  /// What a wallet takes. Whoever has it can claim the money.
  final String encoded;

  /// In the smallest part of [unit]: cents for `usd`.
  final int amount;
  final String unit;
  final Uri mint;
  final String? memo;

  /// By which the mint knows each proof. Empty when some are from a keyset of
  /// the version 3, whose curve (BLS12-381) iolite does not have.
  final List<String> secrets;

  const CashuToken({
    required this.encoded,
    required this.amount,
    required this.unit,
    required this.mint,
    this.memo,
    this.secrets = const [],
  });

  /// Null when [encoded] is not a whole token, or holds several mints, which
  /// only the deprecated V3 can.
  static CashuToken? tryParse(String encoded) {
    try {
      final bytes = base64.decode(base64.normalize(encoded.substring(6)));
      return switch (encoded.substring(0, 6)) {
        'cashuA' => _fromV3(encoded, jsonDecode(utf8.decode(bytes)) as Map),
        'cashuB' => _fromV4(encoded, cbor.decode(bytes).toObject()! as Map),
        _ => null,
      };
    } catch (_) {
      return null;
    }
  }

  static CashuToken? _fromV3(String encoded, Map<Object?, Object?> json) {
    final entries = (json['token']! as List).cast<Map<Object?, Object?>>();
    return _checked(
      encoded,
      mint: {for (final entry in entries) entry['mint']! as String}.single,
      unit: json['unit'] as String? ?? 'sat',
      memo: json['memo'] as String?,
      proofs: [
        for (final entry in entries)
          for (final proof in (entry['proofs']! as List).cast<Map>())
            (
              amount: proof['amount'] as int,
              secret: proof['secret'],
              isOnSecp256k1: switch (proof['id']) {
                final String id => _oldKeyset.hasMatch(id),
                _ => false,
              },
            ),
      ],
    );
  }

  static CashuToken? _fromV4(String encoded, Map<Object?, Object?> map) =>
      _checked(
        encoded,
        mint: map['m']! as String,
        unit: map['u']! as String,
        memo: map['d'] as String?,
        proofs: [
          for (final keyset in (map['t']! as List).cast<Map>())
            for (final proof in (keyset['p'] as List).cast<Map>())
              (
                amount: proof['a'] as int,
                secret: proof['s'],
                isOnSecp256k1: switch (keyset['i']) {
                  [0 || 1, ...] => true,
                  _ => false,
                },
              ),
        ],
      );

  static CashuToken? _checked(
    String encoded, {
    required String mint,
    required String unit,
    required String? memo,
    required List<_Proof> proofs,
  }) {
    final uri = Uri.parse(mint);
    if (!uri.isScheme('https') && !uri.isScheme('http')) return null;
    if (uri.host.isEmpty || !_unit.hasMatch(unit)) return null;
    var total = 0;
    for (final (:amount, secret: _, isOnSecp256k1: _) in proofs) {
      if (amount < 0 || amount > _maxAmount - total) return null;
      total += amount;
    }
    if (total == 0) return null;
    final note = memo?.trim() ?? '';
    final secrets = [
      for (final (:secret, :isOnSecp256k1, amount: _) in proofs)
        if (secret is String && isOnSecp256k1) secret,
    ];
    return CashuToken(
      encoded: encoded,
      amount: total,
      unit: unit.toLowerCase(),
      mint: uri,
      memo: note.isEmpty ? null : note,
      secrets: secrets.length == proofs.length ? secrets : const [],
    );
  }

  static final _unit = RegExp(r'^\w{1,16}$');

  /// The id of a keyset before the version 3 (NUT-02).
  static final _oldKeyset = RegExp(r'^0[01][0-9a-fA-F]+$');

  /// The largest integer the web counts without a mistake.
  static const _maxAmount = 9007199254740991;
}

const _token = r'(?:cashu:(?://)?)?(cashu[AB][\w+/-]+=*)';
final _tokens = RegExp(
  // the marks of code around a token go with it
  '(`{1,3})\\s*$_token\\s*\\1'
  // one in an address belongs to it
  '|(?<![\\w/=?&#%.+-])$_token',
);

typedef FoundCashuToken = ({int start, int end, CashuToken token});

/// The Cashu tokens in [text], in order. What looks like one and does not
/// read as one is left out.
List<FoundCashuToken> cashuTokensIn(String text) => [
  for (final match in _tokens.allMatches(text))
    if (CashuToken.tryParse((match[2] ?? match[3])!) case final token?)
      (start: match.start, end: match.end, token: token),
];
