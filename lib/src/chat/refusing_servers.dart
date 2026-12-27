import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';

import 'chat_store.dart';

/// Knows the file servers that refuse every encrypted file, as those that take
/// pictures and videos alone do.
class RefusingServers {
  final ChatStore store;
  final Blossom blossom;
  final LocalSignerFactory signerFactory;

  /// What [has] gives may have changed.
  final void Function() onChanged;

  /// Completes when what is under way should stop.
  final Future<void> closed;

  final _refusing = <String>{};

  RefusingServers({
    required this.store,
    required this.blossom,
    required this.signerFactory,
    required this.onChanged,
    required this.closed,
  });

  static const _type = 'application/octet-stream';
  static const _size = 1024;

  /// How long a server has to take the file of [takesFiles].
  static const _patience = Duration(seconds: 20);

  Future<void> open() async => _refusing.addAll(await store.refusingServers());

  bool has(String server) => _refusing.contains(server);

  /// Asks each of [servers] whether it would take an encrypted file (BUD-06),
  /// and sends none. Some only tell when they get one: see [note].
  Future<void> ask(List<String> servers) async {
    final unknown = servers.whereNot(has).toList();
    if (unknown.isEmpty) return;
    final List<BlobUploadCheck> checks;
    try {
      checks = await blossom.checkUpload(
        sha256: '${sha256.convert(_randomBytes())}',
        contentLength: _size,
        contentType: _type,
        serverUrls: unknown,
        auth: const AuthPolicy.never(),
        abortTrigger: closed,
      );
    } on Exception {
      return;
    }
    await _keep({
      for (final check in checks)
        if (_isRefusal(check.statusCode)) check.serverUrl: true,
    });
  }

  /// Takes what each server answered to an encrypted file.
  Future<void> note(List<BlobUploadResult> results) => _keep({
    for (final result in results)
      if (result.success)
        result.serverUrl: false
      else if (_isRefusal(result.statusCode))
        result.serverUrl: true,
  });

  /// Whether [server] takes an encrypted file from anyone: it is sent a small
  /// one, then asked to drop it.
  Future<bool> takesFiles(String server) async {
    final signer = signerFactory.createWithNewKeyPair();
    final auth = AuthPolicy.require(signer);
    final file = _randomBytes();
    final tooLate = Completer<void>();
    final patience = Timer(_patience, tooLate.complete);
    try {
      final results = await blossom
          .uploadBlob(
            data: file,
            serverUrls: [server],
            contentType: _type,
            auth: auth,
            abortTrigger: Future.any([closed, tooLate.future]),
          )
          .done;
      await note(results);
      if (!results.any((result) => result.success)) return false;
    } on Exception {
      return false;
    } finally {
      patience.cancel();
    }
    unawaited(
      blossom
          .deleteBlob(
            sha256: '${sha256.convert(file)}',
            serverUrls: [server],
            auth: auth,
          )
          .then((_) {}, onError: (_) {}),
    );
    return true;
  }

  /// Unlike the other refusals, it depends neither on who sends the file nor on
  /// its size.
  static bool _isRefusal(int? status) => status == 415;

  Future<void> _keep(Map<String, bool> found) async {
    var isNew = false;
    found.forEach((server, refuses) {
      if (refuses ? _refusing.add(server) : _refusing.remove(server)) {
        isNew = true;
      }
    });
    if (!isNew) return;
    onChanged();
    await store.putRefusingServers(_refusing);
  }

  static Uint8List _randomBytes() {
    final random = Random.secure();
    return Uint8List.fromList([
      for (var i = 0; i < _size; i++) random.nextInt(256),
    ]);
  }
}
