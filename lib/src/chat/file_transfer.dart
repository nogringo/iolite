import 'dart:async';

import 'package:flutter/foundation.dart';

/// A file on its way to or from a server: how far it is, from 0 to 1, or null
/// while nothing says. The user can stop it.
class FileTransfer extends ValueNotifier<double?> {
  final _stop = Completer<void>();

  FileTransfer() : super(null);

  bool get isStopped => _stop.isCompleted;

  /// Completes once it is to stop.
  Future<void> get stopped => _stop.future;

  void stop() {
    if (!isStopped) _stop.complete();
  }

  /// Says that [done] of [total] went through.
  void moved(int done, int? total) =>
      value = total == null || total <= 0 ? null : (done / total).clamp(0, 1);
}

/// Those under way in a session, which stops them all when it ends.
class FileTransfers {
  final _underWay = <FileTransfer>{};
  var _isStopped = false;

  FileTransfer follow(FileTransfer transfer) {
    _underWay.add(transfer);
    if (_isStopped) transfer.stop();
    return transfer;
  }

  void done(FileTransfer transfer) => _underWay.remove(transfer);

  /// Stops those under way, and each one that starts from now on.
  void stopAll() {
    _isStopped = true;
    for (final transfer in _underWay.toList()) {
      transfer.stop();
    }
  }
}
