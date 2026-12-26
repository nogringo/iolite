import 'dart:async';

import 'package:dostr_core/dostr_core.dart';

/// A signer that waits for the user, on another device.
class AskingSigner implements NostrSigner {
  final _requests = StreamController<List<PendingSignerRequest>>.broadcast();

  @override
  final publicKey = 'a' * 64;

  @override
  var pendingRequests = <PendingSignerRequest>[];

  @override
  Stream<List<PendingSignerRequest>> get pendingRequestsStream =>
      _requests.stream;

  void ask([String id = '1']) => _requests.add(
    pendingRequests = [
      ...pendingRequests,
      PendingSignRequest(
        id: id,
        createdAt: DateTime(2026),
        signerPubkey: publicKey,
        event: Nip01Event(
          pubkey: publicKey,
          kind: 1,
          tags: const [],
          content: '',
        ),
      ),
    ],
  );

  @override
  bool cancelRequest(String requestId) {
    _requests.add(
      pendingRequests = [
        for (final request in pendingRequests)
          if (request.id != requestId) request,
      ],
    );
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
