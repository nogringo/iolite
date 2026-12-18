import 'dart:convert';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip07/dostr_nip07.dart';
import 'package:dostr_nip46/dostr_nip46.dart';
import 'package:dostr_nip55/dostr_nip55.dart';
import 'package:dostr_noble/dostr_noble.dart';

/// Turns a signer into what secure storage keeps of it, and back. The
/// identity and the data keys are saved the same way.
class SignerCodec {
  final RelayReqs relayReqs;
  final RelayPublishes relayPublishes;
  final LocalSignerFactory signerFactory;

  /// Gets the auth challenges of a restored NIP-46 signer.
  final void Function(String url) bunkerAuthCallback;

  const SignerCodec({
    required this.relayReqs,
    required this.relayPublishes,
    required this.signerFactory,
    required this.bunkerAuthCallback,
  });

  /// Null for a signer of a kind this cannot restore.
  Map<String, String?>? encode(NostrSigner signer) {
    Map<String, String?> saved(String kind, [String? seed]) => {
      'kind': kind,
      'pubkey': signer.publicKey,
      'seed': seed,
    };
    return switch (signer) {
      Nip07Signer() => saved('nip07'),
      Nip55Signer(:final signerApp) => saved('nip55', signerApp.package),
      Nip46Signer(:final connection) => saved('nip46', jsonEncode(connection)),
      Bip340Signer(privateKey: final String privateKey) ||
      WebSigner(
        privateKey: final String privateKey,
      ) => saved('nsec', privateKey),
      _ => null,
    };
  }

  /// Null for an entry this cannot read. A restored signer asks nothing of
  /// its extension, app or bunker until its first request.
  NostrSigner? decode(Object? entry) {
    try {
      return switch (entry) {
        {'kind': 'nip07', 'pubkey': final String pubkey} => Nip07Signer(
          publicKey: pubkey,
        ),
        {
          'kind': 'nip55',
          'pubkey': final String pubkey,
          'seed': final String? package,
        } =>
          Nip55Signer(
            publicKey: pubkey,
            signerApp: Nip55SignerApp(package: package),
          ),
        {
          'kind': 'nip46',
          'pubkey': final String pubkey,
          'seed': final String connection,
        } =>
          Nip46Signer(
            connection: BunkerConnection.fromJson(jsonDecode(connection)),
            publicKey: pubkey,
            relayReqs: relayReqs,
            relayPublishes: relayPublishes,
            authCallback: bunkerAuthCallback,
            signerFactory: signerFactory,
          ),
        {'kind': 'nsec', 'seed': final String privateKey} =>
          signerFactory.create(privateKey),
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }

  static String? kindOf(NostrSigner? signer) => switch (signer) {
    CachedNostrSigner(:final signer) => kindOf(signer),
    Nip07Signer() => 'nip07',
    Nip55Signer() => 'nip55',
    Nip46Signer() => 'nip46',
    null => null,
    _ => 'nsec',
  };

  /// The private key of a signer that holds one, for the user to back up.
  static String? privateKeyOf(NostrSigner? signer) => switch (signer) {
    CachedNostrSigner(:final signer) => privateKeyOf(signer),
    Bip340Signer(:final privateKey) => privateKey,
    WebSigner(:final privateKey) => privateKey,
    _ => null,
  };
}
