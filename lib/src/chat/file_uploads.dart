import 'dart:async';

import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:flutter/foundation.dart' show listEquals;

import '../blossom_uploads.dart';
import '../config.dart';
import '../link_previews.dart';
import '../server_list_editor.dart';
import '../storage/local_file.dart';
import 'chat_file_exception.dart';
import 'chat_store.dart';
import 'file_cipher.dart';
import 'file_transfer.dart';
import 'models.dart';
import 'refusing_servers.dart';

/// Where the files of the user go, encrypted, and how they leave: the servers
/// of who receives them, those the identity lists (kind 10063), or those of
/// iolite. The identity signs nothing for it.
class FileUploads {
  final ChatStore store;
  final Blossom blossom;
  final BlossomServersFetcher blossomServers;
  final LocalSignerFactory signerFactory;

  /// Finds where people receive the files sent to them (kind 11708), null to
  /// send every file by link.
  final ReplaceableFetcher? inboxServersFetcher;

  /// The identity.
  final String me;

  /// Where a file goes when the identity lists no Blossom server, unless it is
  /// sent later: it keeps files four weeks. Null to go to
  /// [defaultFileServers] at once.
  final String? proposedFileServer;

  /// Where a file goes when the identity lists no Blossom server, and
  /// [proposedFileServer] does not take it.
  final List<String> defaultFileServers;

  /// Where the copy of a file goes when too few of the others take it.
  final List<String> spareFileServers;

  /// The active data keys this device signs with.
  final List<NostrSigner> Function() writableKeys;

  /// The data keys this device reaches, those that were replaced included.
  final List<NostrSigner> Function() dataKeysHere;

  /// Completes when the session ends.
  final Future<void> closed;
  final bool Function() isStarted;
  final bool Function() isClosing;
  final bool Function() isDisposed;

  /// Has the session wait for what is on its way to the store.
  final Future<void> Function(Future<void> write) writing;
  final void Function() onChanged;

  late final _refusingServers = RefusingServers(
    store: store,
    blossom: blossom,
    signerFactory: signerFactory,
    onChanged: onChanged,
    closed: closed,
  );

  /// Where the identity puts its files (kind 10063), as last read.
  List<String> _ownFileServers = const [];

  /// Those that take files from any key.
  late final openServers = {...defaultFileServers, ...spareFileServers};

  FileUploads({
    required this.store,
    required this.blossom,
    required this.blossomServers,
    required this.signerFactory,
    required this.inboxServersFetcher,
    required this.me,
    required this.proposedFileServer,
    required this.defaultFileServers,
    required this.spareFileServers,
    required this.writableKeys,
    required this.dataKeysHere,
    required this.closed,
    required this.isStarted,
    required this.isClosing,
    required this.isDisposed,
    required this.writing,
    required this.onChanged,
  });

  Future<void> open() => _refusingServers.open();

  /// The servers the identity lists that refuse the files it sends, since these
  /// are encrypted.
  Set<String> get refusing => {
    for (final server in _ownFileServers)
      if (_refusingServers.has(server)) server,
  };

  /// Whether [server] takes a file from this device. It is sent one.
  Future<bool> takesFiles(String server) {
    final taken = _refusingServers.takesFiles(server);
    unawaited(writing(taken));
    return taken;
  }

  /// Puts the files where [list] says, a kind 10063 that the identity just
  /// published or read.
  void useServers(Nip01Event? list) {
    _setServers([if (list != null) ...blossomServersOf(list)]);
    if (isStarted() && !isClosing()) {
      unawaited(writing(_refusingServers.ask(_ownFileServers)));
    }
  }

  void _setServers(List<String> servers) {
    if (listEquals(servers, _ownFileServers)) return;
    _ownFileServers = servers;
    onChanged();
  }

  /// The servers the identity lists, as the relays have them now.
  Future<List<String>> readServers() async {
    final servers = await blossomServersFor(blossomServers, me, fallback: []);
    _setServers(servers);
    return servers;
  }

  /// Reads them, and asks those that were not asked yet whether they take
  /// what the identity sends.
  Future<void> checkServers() async {
    final List<String> servers;
    try {
      servers = await readServers();
    } on StateError {
      // the relays are closed before the answer came
      return;
    }
    if (!isClosing()) await writing(_refusingServers.ask(servers));
  }

  /// What a message says of [file], but for where it is, and what to upload.
  Future<(ChatFile, LocalFile)> encrypt(
    LocalFile file, {
    required String mimeType,
    int? width,
    int? height,
  }) async {
    if (file.length > kMaxFileBytes) {
      throw const ChatFileException(ChatFileProblem.tooLarge);
    }
    final key = randomBytes(32);
    final nonce = randomBytes(12);
    final ({LocalFile file, String hash}) encrypted;
    try {
      encrypted = await encryptFile(file, key: key, nonce: nonce);
    } on LocalFileException catch (e) {
      throw ChatFileException(ChatFileProblem.notWritten, e.details);
    }
    final described = ChatFile(
      url: '',
      mimeType: mimeType,
      key: key,
      nonce: nonce,
      sha256: encrypted.hash,
      width: width,
      height: height,
      size: encrypted.file.length,
    );
    return (described, encrypted.file);
  }

  /// A private key made to upload one file.
  String newKey() => signerFactory.generateKeyPair().privateKey;

  /// Puts [encrypted], the bytes of [file], where docs/services.md says, and
  /// gives what each server answered, and whether [fileKey] signed the uploads
  /// that worked.
  ///
  /// Between two people it goes to the inbox servers of the recipient (kind
  /// 11708), for them and for [fileKey], which the other devices of the user
  /// read it with. Otherwise, or when none of those takes it, it goes by link:
  /// to the servers the identity lists (kind 10063), uploaded by a data key
  /// they may have allowed, or else by [fileKey] to [proposedFileServer], then
  /// to [defaultFileServers] when it does not take it. A file sent [later]
  /// goes by link alone, and not to [proposedFileServer]: they may forget it
  /// before it goes out.
  ///
  /// Throws a [ChatFileException] once [transfer] stopped.
  Future<({List<BlobUploadResult> results, bool byFileKey})> upload(
    ChatFile file,
    LocalFile encrypted, {
    required Set<String> others,
    required String fileKey,
    required FileTransfer transfer,
    bool later = false,
  }) async {
    final hash = file.sha256!;
    final tried = <String>[];
    Future<List<BlobUploadResult>> uploadTo(
      List<String> servers,
      NostrSigner signer, {
      List<String>? readers,
    }) async {
      tried.addAll(servers);
      try {
        return await _uploadTo(
          servers,
          encrypted,
          hash: hash,
          signer: signer,
          readers: readers,
          transfer: transfer,
        );
      } on ChatFileException {
        // one of them may have it already
        if (transfer.isStopped && !isClosing() && tried.isNotEmpty) {
          final urls = [for (final server in tried) '$server/$hash'];
          unawaited(delete(file.at(urls), fileKey: fileKey));
        }
        rethrow;
      }
    }

    final key = signerFactory.create(fileKey);
    final results = <BlobUploadResult>[];
    final recipients = others.difference({me});
    if (!later && recipients.length == 1) {
      final readers = [recipients.single, key.publicKey];
      for (final server in await inboxServersOf(recipients.single)) {
        // one at a time: a token names the servers it is for
        results.addAll(await uploadTo([server], key, readers: readers));
      }
      if (results.any((result) => result.success)) {
        return (results: results, byFileKey: true);
      }
    }
    final listed = await readServers();
    if (listed.isNotEmpty) {
      results.addAll(await uploadTo(listed, writableKeys().first));
      return (results: results, byFileKey: false);
    }
    if (proposedFileServer case final server? when !later) {
      results.addAll(await uploadTo([server], key));
      if (results.any((result) => result.success)) {
        return (results: results, byFileKey: true);
      }
    }
    results.addAll(await uploadTo(defaultFileServers, key));
    return (results: results, byFileKey: true);
  }

  /// What each of [servers] answers to [encrypted] when [signer] uploads it,
  /// for [readers] alone when there are some (BUD inbox servers). One that says
  /// it would refuse a file of this size is not sent it (BUD-06).
  Future<List<BlobUploadResult>> _uploadTo(
    List<String> servers,
    LocalFile encrypted, {
    required String hash,
    required NostrSigner signer,
    required FileTransfer transfer,
    List<String>? readers,
  }) async {
    const stopped = ChatFileException(ChatFileProblem.stopped);
    if (transfer.isStopped) throw stopped;
    if (servers.isEmpty) return const [];
    final upload = blossom.uploadBlobFromStream(
      openRead: encrypted.openRead,
      contentLength: encrypted.length,
      serverUrls: servers,
      contentType: 'application/octet-stream',
      auth: AuthPolicy.require(signer),
      precomputedSha256: hash,
      pinFor: readers,
      abortTrigger: transfer.stopped,
    );
    final following = upload.progress.listen(
      // the servers left then copy it from the first, which says nothing
      (progress) => transfer.value = progress.phase == UploadPhase.uploading
          ? progress.progressPhase
          : null,
    );
    try {
      final results = await upload.done;
      if (transfer.isStopped) throw stopped;
      unawaited(writing(_refusingServers.note(results)));
      return results;
    } on Exception catch (e) {
      if (transfer.isStopped) throw stopped;
      throw ChatFileException(ChatFileProblem.notUploaded, '$e');
    } finally {
      await following.cancel();
      transfer.value = null;
    }
  }

  /// Why none of the servers that gave [results] has the file.
  static ChatFileException refusedBy(List<BlobUploadResult> results) =>
      results.isNotEmpty && results.every((r) => r.statusCode == 413)
      ? ChatFileException(
          ChatFileProblem.tooLargeForServers,
          {for (final r in results) Uri.parse(r.serverUrl).host}.join(', '),
        )
      : ChatFileException(ChatFileProblem.notUploaded, uploadRefusals(results));

  /// The inbox servers [pubkey] lists, as origins: the first few.
  Future<List<String>> inboxServersOf(String pubkey) async =>
      switch (await inboxServersFetcher?.lookup(pubkey)) {
        EventFound(:final event) => inboxServersIn(
          event,
        ).take(_maxInboxServers).toList(),
        _ => const [],
      };

  /// Uploads to more would be a way to have the sender's device fill servers.
  static const _maxInboxServers = 3;

  /// Where the copy of a file may go, the best first: the servers the identity
  /// lists, then the others. That of iolite is left out: it forgets.
  Future<List<String>> copyServers() async {
    final listed = await readServers();
    return [
      for (final server in {...listed, ...openServers})
        if (server != defaultInboxServer &&
            server != proposedFileServer &&
            isOnTheInternet(Uri.parse(server)))
          server,
    ];
  }

  /// See [FileCopies.upload]. The key made for the copy signs, or a data key
  /// for the servers that only the user lists, which may allow it alone.
  Future<List<BlobUploadResult>> uploadCopy(
    List<String> servers,
    FileCopy copy,
    LocalFile encrypted,
    FileTransfer transfer,
  ) async {
    final signer = openServers.contains(servers.first)
        ? signerFactory.create(copy.fileKey)
        : writableKeys().firstOrNull;
    if (signer == null) return const [];
    try {
      return await _uploadTo(
        servers,
        encrypted,
        hash: copy.sha256,
        signer: signer,
        transfer: transfer,
      );
    } on ChatFileException {
      return const [];
    }
  }

  /// Has the servers drop [copy], the copy of a file whose message left.
  Future<void> deleteCopy(FileCopy copy) async {
    final (open, others) = (<String>[], <String>[]);
    for (final server in copy.servers) {
      (openServers.contains(server) ? open : others).add(server);
    }
    await deleteBlob(copy.sha256, open, [signerFactory.create(copy.fileKey)]);
    await deleteBlob(copy.sha256, others, dataKeysHere());
  }

  /// Has the servers drop [file]. Only the key that uploaded it can: the key
  /// made for it when there is one, then each data key, since any of them may
  /// have uploaded it. A server that is not reached keeps it.
  Future<void> delete(ChatFile file, {String? fileKey}) async {
    final hash = file.sha256;
    if (hash == null) return;
    final servers = {
      for (final url in [file.url, ...file.fallbacks]) Uri.parse(url).origin,
    }.toList();
    await deleteBlob(hash, servers, [
      if (fileKey != null) signerFactory.create(fileKey),
      ...dataKeysHere(),
    ]);
  }

  /// Tries each of [signers] until one is the key that uploaded the blob.
  Future<void> deleteBlob(
    String hash,
    List<String> servers,
    List<NostrSigner> signers,
  ) async {
    if (servers.isEmpty) return;
    for (final signer in signers) {
      if (isDisposed()) return;
      try {
        final results = await blossom.deleteBlob(
          sha256: hash,
          serverUrls: servers,
          auth: AuthPolicy.require(signer),
        );
        if (results.any((result) => result.success)) return;
      } catch (_) {
        // nobody waits for it: the next key may be the one that uploaded
      }
    }
  }
}
