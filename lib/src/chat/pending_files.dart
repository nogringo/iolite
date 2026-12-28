import 'dart:async';
import 'dart:math';

import 'package:dostr_core/dostr_core.dart';

import '../blossom_uploads.dart';
import '../storage/local_file.dart';
import 'chat_file_exception.dart';
import 'chat_store.dart';
import 'file_downloads.dart';
import 'file_transfer.dart';
import 'file_uploads.dart';
import 'models.dart';
import 'pending_file.dart';

/// Sends the message that names a file, once the servers have it.
typedef SendFileMessage = Future<Nip01Event> Function(
  Set<String> others, {
  required int kind,
  required String content,
  List<List<String>> tags,
  String? fileKey,
  OpeningFile? opening,
});

/// The files the user sends: on their way to the servers, or waiting on this
/// device for one of them to answer, at the next launch too.
class PendingFiles {
  final ChatStore store;
  final FileUploads uploads;
  final FileDownloads downloads;
  final FileTransfers transfers;

  /// The identity.
  final String me;
  final SendFileMessage sendMessage;

  /// Whether this device reaches a data key to write with.
  final bool Function() canWrite;

  /// A file waits for those people.
  final void Function(Set<String> others) onPending;
  final void Function() onChanged;
  final bool Function() isClosing;
  final bool Function() isDisposed;

  final _files = <String, PendingFile>{};

  /// Those no server answered for, shown until they are sent.
  final _waiting = <String>{};
  var _sendingWaiting = false;
  var _failures = 0;
  Timer? _timer;

  PendingFiles({
    required this.store,
    required this.uploads,
    required this.downloads,
    required this.transfers,
    required this.me,
    required this.sendMessage,
    required this.canWrite,
    required this.onPending,
    required this.onChanged,
    required this.isClosing,
    required this.isDisposed,
  });

  /// Takes out of the store those the last session left.
  Future<void> open() async {
    for (final file in await store.pendingFiles(newKey: uploads.newKey)) {
      _files[file.id] = file;
      _waiting.add(file.id);
      onPending(file.others);
    }
  }

  bool has(String id) => _files.containsKey(id);

  /// Sends a file to [others], as a NIP-17 kind 15. It is encrypted with a
  /// key only the message carries, and uploaded where [FileUploads.upload]
  /// says, never by the identity, which signs no more than for a text.
  /// [replyTag] names the message it answers.
  ///
  /// When no server answers, the file waits on this device and is sent once
  /// one does, see [of]. A temporary [file] moves to where the message keeps
  /// it, once sent.
  ///
  /// Throws a [ChatFileException] when the file is too large, every server
  /// refused it, or [transfer] was stopped. One that is refused once the user
  /// left, as [hasLeft] says, stays among the pending ones with its refusal
  /// instead.
  Future<void> send(
    Set<String> others,
    LocalFile file, {
    required String mimeType,
    int? width,
    int? height,
    List<String>? replyTag,
    FileTransfer? transfer,
    bool Function()? hasLeft,
  }) async {
    final way = transfer ?? FileTransfer();
    final (described, encrypted) = await uploads.encrypt(
      file,
      mimeType: mimeType,
      width: width,
      height: height,
    );
    if (way.isStopped) {
      await encrypted.discard();
      throw const ChatFileException(ChatFileProblem.stopped);
    }
    final pending = PendingFile(
      id: hexOf(randomBytes(16)),
      others: others,
      file: described,
      replyTag: replyTag,
      createdAt: _now(),
      fileKey: uploads.newKey(),
    );
    final LocalFile kept;
    try {
      kept = await store.putPendingFile(pending, encrypted);
    } on LocalFileException catch (e) {
      await encrypted.discard();
      throw ChatFileException(ChatFileProblem.notWritten, e.details);
    }
    _files[pending.id] = pending;
    onPending(others);
    // whoever opens the message meanwhile waits, rather than download it
    final keeping = Completer<LocalFile>()..future.ignore();
    final Nip01Event? sent;
    try {
      sent = await _sendPending(
        pending,
        kept,
        transfer: way,
        clear: keeping.future,
      );
      if (sent != null) keeping.complete(await downloads.keep(sent.id, file));
    } on LocalFileException catch (e) {
      // sent all the same: this device downloads it to open it
      keeping.completeError(
        ChatFileException(ChatFileProblem.notWritten, e.details),
      );
      return;
    } catch (e) {
      // the next launch sends it
      if (isClosing()) return;
      final isGivenUp = !_files.containsKey(pending.id);
      if (e is Exception && !isGivenUp && (hasLeft?.call() ?? false)) {
        pending.refusal = e;
        _waiting.add(pending.id);
        onChanged();
        return;
      }
      await cancel(pending);
      rethrow;
    } finally {
      downloads.stopExpecting(way);
    }
    if (sent != null) return;
    if (isClosing()) return;
    _waiting.add(pending.id);
    onChanged();
    _sendWaitingLater();
  }

  /// The files of a conversation that are on their way to the servers, that no
  /// server answered for yet, or that were refused since.
  List<PendingFile> of(String conversationId) => [
    for (final file in _files.values)
      if (conversationIdOf({me, ...file.others}) == conversationId) file,
  ];

  /// Gives up on [file], and stops it when it is on its way.
  Future<void> cancel(PendingFile file) async {
    _waiting.remove(file.id);
    if (_files.remove(file.id) != null) onChanged();
    file.transfer?.stop();
    await store.deletePendingFile(file.id);
  }

  Future<void> retry(PendingFile file) async {
    file.refusal = null;
    onChanged();
    await sendWaiting();
  }

  void _sendWaitingLater() {
    _timer?.cancel();
    final wait = Duration(seconds: 10 * (1 << min(_failures, 6)));
    _failures++;
    _timer = Timer(wait, sendWaiting);
  }

  Future<void> sendWaiting() async {
    if (_sendingWaiting || isDisposed() || !canWrite()) return;
    _timer?.cancel();
    _sendingWaiting = true;
    try {
      for (final id in _waiting.toList()) {
        final file = _files[id];
        if (file != null && file.refusal == null) await _sendWaiting(file);
        if (isDisposed()) return;
      }
    } finally {
      _sendingWaiting = false;
    }
    if (_files.values.any(
      (file) => _waiting.contains(file.id) && file.refusal == null,
    )) {
      _sendWaitingLater();
    } else {
      _failures = 0;
    }
  }

  Future<void> _sendWaiting(PendingFile file) async {
    try {
      final encrypted = await store.pendingBlob(file.id);
      if (encrypted == null) return await cancel(file);
      if (await _sendPending(file, encrypted) != null) onChanged();
    } on Exception catch (e) {
      file.refusal = e;
      onChanged();
    }
  }

  /// Uploads [encrypted] and sends the message that names it. Null when no
  /// server answered. Throws a [ChatFileException] when every server refused, or
  /// when the user gave up on [pending] meanwhile. [clear] is what the message
  /// opens to, when this device has it.
  Future<Nip01Event?> _sendPending(
    PendingFile pending,
    LocalFile encrypted, {
    FileTransfer? transfer,
    Future<LocalFile>? clear,
  }) async {
    final way = pending.transfer = transfers.follow(transfer ?? FileTransfer());
    onChanged();
    try {
      final (:results, :byFileKey) = await uploads.upload(
        pending.file,
        encrypted,
        others: pending.others,
        fileKey: pending.fileKey,
        transfer: way,
      );
      final urls = uploadedUrls(results, pending.file.sha256!);
      final file = urls.isEmpty ? null : pending.file.at(urls);
      final fileKey = byFileKey ? pending.fileKey : null;
      if (file == null) {
        if (results.any(mayTakeLater)) return null;
        throw FileUploads.refusedBy(results);
      }
      final sent = await sendMessage(
        pending.others,
        kind: kFileMessageKind,
        content: file.url,
        tags: [?pending.replyTag, ...file.toTags()],
        fileKey: fileKey,
        opening: clear == null ? null : (file: clear, transfer: way),
      );
      _files.remove(pending.id);
      _waiting.remove(pending.id);
      await store.deletePendingFile(pending.id);
      return sent;
    } finally {
      transfers.done(way);
      pending.transfer = null;
      onChanged();
    }
  }

  void cancelTimer() => _timer?.cancel();

  static int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;
}
