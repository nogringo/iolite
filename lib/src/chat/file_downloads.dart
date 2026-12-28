import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:collection/collection.dart' show IterableIntegerExtension;
import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';

import '../blossom_uploads.dart';
import '../storage/local_file.dart';
import 'chat_file_exception.dart';
import 'chat_store.dart';
import 'file_cipher.dart';
import 'file_servers.dart';
import 'file_transfer.dart';
import 'models.dart';

/// A file that is on its way to this device, for whoever opens its message
/// meanwhile.
typedef OpeningFile = ({Future<LocalFile> file, FileTransfer transfer});

/// The files of the messages on this device: those this session opened, and
/// how one that is not here comes from the servers, decrypted, then stays.
class FileDownloads {
  final ChatStore store;
  final Blossom blossom;
  final BlossomServersFetcher blossomServers;

  /// For what dostr_blossom does not ask a file server.
  final FileServerRequests requests;
  final LocalSignerFactory signerFactory;
  final NostrSigner identity;
  final FileTransfers transfers;

  /// The inbox servers someone lists, as origins.
  final Future<List<String>> Function(String pubkey) inboxServersOf;

  /// The private key that uploaded the file of a message the user sent, when
  /// it was made for that file.
  final String? Function(String id) fileKeyOf;

  /// The copy of the file of a message, if any, which asks nothing of the
  /// identity.
  final Future<FileCopy?> Function(ChatMessage message, FileTransfer transfer)
  findCopy;
  final bool Function(String id) hasCopy;

  /// Whether this device still has a message.
  final bool Function(String id) holds;

  /// Whether a message is to be sent later.
  final bool Function(String id) isScheduled;

  /// A file is on this device from now on.
  final void Function() onKept;

  /// Has the session wait for what is on its way to the store.
  final Future<void> Function(Future<void> write) writing;
  final bool Function() isClosing;

  /// The files opened in this session, decrypted, by message id. Where they are
  /// held in memory, the oldest leave first once they weigh more than
  /// [_maxFilesInMemory].
  final _files = <String, LocalFile>{};
  final _openingFiles = <String, OpeningFile>{};
  var _filesInMemory = 0;
  static const _maxFilesInMemory = 64 * 1024 * 1024;

  /// What the identity signed to read the files of each of its inbox servers,
  /// by origin.
  final _readTokens = <String, ({String header, int expiresAt})>{};

  FileDownloads({
    required this.store,
    required this.blossom,
    required this.blossomServers,
    required this.requests,
    required this.signerFactory,
    required this.identity,
    required this.transfers,
    required this.inboxServersOf,
    required this.fileKeyOf,
    required this.findCopy,
    required this.hasCopy,
    required this.holds,
    required this.isScheduled,
    required this.onKept,
    required this.writing,
    required this.isClosing,
  });

  String get _me => identity.publicKey;

  /// The file of [message] when this session already opened it.
  LocalFile? opened(ChatMessage message) => _files[message.id];

  /// How far the file of [message] is, null when it is not being opened.
  FileTransfer? openingOf(ChatMessage message) =>
      _openingFiles[message.id]?.transfer;

  /// The file of [message], from this device when it was opened or sent
  /// here, or else downloaded and decrypted, then kept. Throws a
  /// [ChatFileException] when no server has it, it is not what the message
  /// names, or the transfer of [openingOf] was stopped.
  Future<LocalFile> open(ChatMessage message) {
    final opened = _files[message.id];
    if (opened != null) return Future.value(opened);
    if (_openingFiles[message.id] case final opening?) return opening.file;
    final transfer = transfers.follow(FileTransfer());
    // a block: whenComplete would wait for the future that remove returns
    final file = _open(message, transfer).whenComplete(() {
      transfers.done(transfer);
      _openingFiles.remove(message.id);
    });
    _openingFiles[message.id] = (file: file, transfer: transfer);
    return file;
  }

  Future<LocalFile> _open(ChatMessage message, FileTransfer transfer) async {
    final file = message.file;
    if (file == null) throw const ChatFileException(ChatFileProblem.damaged);
    try {
      if (await store.file(message.id) case final kept?) {
        _remember(message.id, kept);
        return kept;
      }
      final clear = await download(message, file, transfer);
      return holds(message.id) ? await keep(message.id, clear) : clear;
    } on LocalFileException catch (e) {
      throw ChatFileException(ChatFileProblem.notWritten, e.details);
    } on ChatFileException catch (e) {
      final isOld = message.createdAt < _now() - _filesKeptFor.inSeconds;
      if (e.problem != ChatFileProblem.notFound || !isOld) rethrow;
      if (hasCopy(message.id)) rethrow;
      throw const ChatFileException(ChatFileProblem.gone);
    }
  }

  /// By the file server of iolite-server, and other inbox servers.
  static const _filesKeptFor = Duration(days: 28);

  /// The [file] of [message], decrypted, from its copy when there is one, which
  /// asks nothing of the identity. Else from its addresses, then from the
  /// servers of its sender (BUD-03). An address that does not serve it to
  /// anyone may serve it to one of its readers, see [_downloadAsReader].
  Future<LocalFile> download(
    ChatMessage message,
    ChatFile file,
    FileTransfer transfer,
  ) async {
    if (await findCopy(message, transfer) case final copy?) {
      try {
        return await _fetch(
          (key: copy.key, nonce: copy.nonce, hash: copy.sha256),
          transfer,
          (cut) => Stream.fromIterable([
            for (final server in copy.servers)
              () => downloadBlob(server, copy.sha256, transfer, cut),
          ]),
        );
      } on ChatFileException catch (e) {
        if (e.problem == ChatFileProblem.stopped) rethrow;
      }
    }
    final hash = file.sha256;
    return _fetch((key: file.key, nonce: file.nonce, hash: hash), transfer, (
      cut,
    ) async* {
      for (final url in [file.url, ...file.fallbacks]) {
        yield () => _downloadByLink(url, transfer, cut);
        yield () => _downloadAsReader(message.id, url, hash, transfer, cut);
      }
      // BUD-03: a blob that left its url may be on the servers of its sender
      if (hash == null) return;
      for (final server in await blossomServersFor(
        blossomServers,
        message.sender,
        fallback: const [],
      )) {
        yield () => downloadBlob(server, hash, transfer, cut);
      }
    });
  }

  /// What the first of the downloads that works gives, decrypted. They all are
  /// of the same file, and go on from where one of them was cut.
  Future<LocalFile> _fetch(
    ({Uint8List key, Uint8List nonce, String? hash}) sealed,
    FileTransfer transfer,
    Stream<Future<LocalFile?> Function()> Function(CutDownload cut) downloads,
  ) async {
    var problem = ChatFileProblem.notFound;
    final hash = sealed.hash;
    final cut = _cutDownloads.remove(hash) ?? CutDownload();

    Future<LocalFile?> openFrom(Future<LocalFile?> Function() download) async {
      final wasCut = cut.length > 0;
      LocalFile? encrypted;
      try {
        encrypted = await download();
      } on LocalFileException {
        rethrow;
      } on Exception {
        // the next address may have it
      }
      try {
        if (transfer.isStopped) {
          throw const ChatFileException(ChatFileProblem.stopped);
        }
        if (encrypted == null) return null;
        transfer.value = null;
        return await decryptFile(
          encrypted,
          key: sealed.key,
          nonce: sealed.nonce,
          hash: hash,
        );
      } on DamagedFileException {
        problem = ChatFileProblem.damaged;
        // what came before the cut may be to blame
        return wasCut && cut.length == 0 ? await openFrom(download) : null;
      } finally {
        await encrypted?.discard();
      }
    }

    try {
      await for (final download in downloads(cut)) {
        final opened = await openFrom(download);
        if (opened != null) return opened;
      }
      throw ChatFileException(problem);
    } on ChatFileException {
      // without a hash, nothing tells what it is the start of
      if (hash != null && !isClosing()) _keepCut(hash, cut);
      rethrow;
    } finally {
      await cut.discard();
    }
  }

  /// What came of the files whose download was cut or stopped, by sha256, for
  /// as long as this session lasts.
  final _cutDownloads = <String, CutDownload>{};

  void _keepCut(String hash, CutDownload cut) {
    if (cut.length == 0) return;
    (_cutDownloads[hash] ??= CutDownload()).takeOver(cut);
    int inMemory() => _cutDownloads.values.map((cut) => cut.inMemory).sum;
    while (inMemory() > _maxFilesInMemory) {
      _cutDownloads.remove(_cutDownloads.keys.first);
    }
  }

  /// The file at [url], as anyone downloads it.
  Future<LocalFile?> _downloadByLink(
    String url,
    FileTransfer transfer,
    CutDownload cut,
  ) async {
    final named = Blossom.sha256MatchIn(url);
    if (named != null && cut.length == 0) {
      try {
        return await downloadBlob(
          url.substring(0, named.start),
          named[1]!.toLowerCase(),
          transfer,
          cut,
        );
      } on LocalFileException {
        rethrow;
      } on Exception {
        // the hash of the url may name something else
        if (transfer.isStopped) rethrow;
      }
    }
    return requests.download(url, transfer: transfer, cut: cut);
  }

  Future<LocalFile?> downloadBlob(
    String server,
    String hash,
    FileTransfer transfer,
    CutDownload cut,
  ) async {
    if (cut.length > 0) {
      final url = Uri.parse(server).resolve('/$hash').toString();
      return requests.download(url, transfer: transfer, cut: cut);
    }
    final blob = await blossom.getBlobStream(
      sha256: hash,
      serverUrls: [server],
      abortTrigger: transfer.stopped,
    );
    try {
      return await LocalFile.write(
        blob.data,
        onWritten: (length) => transfer.moved(length, blob.contentLength),
        onCut: cut.keep,
      );
    } on BlossomHashMismatchException {
      await cut.discard();
      rethrow;
    }
  }

  /// The file at [url] when it was uploaded for its readers alone: the key
  /// made for it reads what the user sent, and the identity what was sent to
  /// its inbox servers. Null when neither is one of them.
  Future<LocalFile?> _downloadAsReader(
    String id,
    String url,
    String? hash,
    FileTransfer transfer,
    CutDownload cut,
  ) async {
    final origin = Uri.parse(url).origin;
    final String authorization;
    if (fileKeyOf(id) case final fileKey?) {
      authorization = await blossomAuthorization(
        signerFactory.create(fileKey),
        verb: 'get',
        server: origin,
        hash: hash,
      );
    } else if ((await inboxServersOf(_me)).contains(origin)) {
      authorization = await _readToken(origin);
    } else {
      return null;
    }
    return requests.download(
      url,
      authorization: authorization,
      maxBytes: kMaxReceivedBytes,
      transfer: transfer,
      cut: cut,
    );
  }

  /// What the identity signs to read every file sent to it on [origin], for a
  /// day: one signature, the first time the user opens such a file.
  Future<String> _readToken(String origin) async {
    final known =
        _readTokens[origin] ??
        switch (jsonDecode(await store.readToken(origin) ?? 'null')) {
          {'header': final String header, 'expiresAt': final int expiresAt} => (
            header: header,
            expiresAt: expiresAt,
          ),
          _ => null,
        };
    if (known != null && known.expiresAt > _now() + 60) {
      return (_readTokens[origin] = known).header;
    }
    final header = await blossomAuthorization(
      identity,
      verb: 'get',
      server: origin,
      lasts: readTokenLifetime,
    );
    final token = (
      header: header,
      expiresAt: _now() + readTokenLifetime.inSeconds,
    );
    _readTokens[origin] = token;
    await store.putReadToken(
      origin,
      jsonEncode({'header': token.header, 'expiresAt': token.expiresAt}),
    );
    return header;
  }

  void _remember(String id, LocalFile file) {
    _filesInMemory += file.inMemory - (_files.remove(id)?.inMemory ?? 0);
    _files[id] = file;
    while (_filesInMemory > _maxFilesInMemory && _files.length > 1) {
      _filesInMemory -= _files.remove(_files.keys.first)!.inMemory;
    }
  }

  /// Keeps the file of the message [id] on this device, until the message
  /// leaves it, and gives it where it is kept.
  Future<LocalFile> keep(String id, LocalFile file) async {
    final putting = store.putFile(id, file);
    // the session waits for it before it ends, whatever comes of it
    unawaited(writing(putting.then((_) {}, onError: (_) {})));
    final kept = await putting;
    // it may have left meanwhile
    if (holds(id) || isScheduled(id)) {
      _remember(id, kept);
      onKept();
    } else {
      await store.deleteFiles([id]);
    }
    return kept;
  }

  /// Has whoever opens the message [id] wait for [opening], rather than
  /// download a file that this device is sending.
  void expect(String id, OpeningFile opening) => _openingFiles[id] = opening;

  /// Nobody waits any more for what [transfer] was to give.
  void stopExpecting(FileTransfer transfer) =>
      _openingFiles.removeWhere((_, opening) => opening.transfer == transfer);

  /// The message [id] left: its file is no longer held open.
  void forget(String id) => _filesInMemory -= _files.remove(id)?.inMemory ?? 0;

  Future<void> close() =>
      Future.wait(_cutDownloads.values.map((cut) => cut.discard()));

  static int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;
}
