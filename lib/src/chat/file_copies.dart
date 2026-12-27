import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import '../blossom_uploads.dart';
import '../storage/local_file.dart';
import 'chat_store.dart';
import 'file_servers.dart';
import 'file_transfer.dart';
import 'models.dart';

/// What the checks found of a server.
class _Server {
  /// When it first failed since it last answered, in milliseconds.
  int? silentSince;

  /// When it last refused a file for another reason than its size.
  int? refusedAt;

  /// It lost files that it had, and they were sent again.
  bool hasLost;

  /// It lost some again after that.
  bool forgets;

  _Server() : hasLost = false, forgets = false;

  _Server.fromJson(Map<String, Object?> json)
    : silentSince = json['silentSince'] as int?,
      refusedAt = json['refusedAt'] as int?,
      hasLost = json['hasLost'] as bool,
      forgets = json['forgets'] as bool;

  Map<String, Object?> toJson() => {
    'silentSince': silentSince,
    'refusedAt': refusedAt,
    'hasLost': hasLost,
    'forgets': forgets,
  };
}

/// Keeps the files of the user on the servers of two operators, for their next
/// devices, and asks these from time to time whether they still have them.
///
/// The servers of a recipient forget a file, and those of a sender are not the
/// user's. A file the user sent to servers that keep it needs no other copy, as
/// long as they do.
class FileCopies {
  final ChatStore store;
  final FileServerRequests requests;

  /// The identity.
  final String me;

  /// Where a copy may go, the best first.
  final Future<List<String>> Function() servers;

  /// Those that take a file from any key, and serve it to a web page.
  final Set<String> openServers;

  /// The copies there are, by message id, the latest message first.
  final Map<String, FileCopy> Function() copies;

  /// The messages whose file is on this device and has no copy, the latest
  /// first. With [all], also those the user sent whose file is not here.
  final Stream<ChatMessage> Function({required bool all}) uncopied;
  final bool Function(String id) holds;

  /// The file of a message as its copy has it, or encrypted for a new one. Null
  /// when this device cannot give it.
  final Future<(FileCopy, LocalFile)?> Function(
    String id,
    FileTransfer transfer,
  )
  seal;

  /// What each server answers, nothing for those that were not reached.
  final Future<List<BlobUploadResult>> Function(
    List<String> servers,
    FileCopy copy,
    LocalFile encrypted,
    FileTransfer transfer,
  )
  upload;
  final Future<void> Function(String id, FileCopy copy) save;

  /// How long the servers are left alone after a check.
  final Duration every;

  /// How long a server does not answer before it counts as gone.
  final Duration patience;

  FileCopies({
    required this.store,
    required this.requests,
    required this.me,
    required this.servers,
    required this.openServers,
    required this.copies,
    required this.uncopied,
    required this.holds,
    required this.seal,
    required this.upload,
    required this.save,
    required this.every,
    required this.patience,
  });

  /// How many operators have each file.
  static const _wanted = 2;

  /// A server that purges by age loses the oldest first.
  static const _oldest = 20;
  static const _others = 30;
  static const _askedAtOnce = 4;

  /// When the last check was, in milliseconds.
  int? _checkedAt;
  final _known = <String, _Server>{};

  /// When each file that too few servers take was last refused.
  final _refusedAt = <String, int>{};

  Future<void>? _running;
  var _isAsked = false;
  var _closed = false;
  FileTransfer? _transfer;

  Future<void> open() async {
    final saved = await store.fileChecks();
    if (saved == null) return;
    _checkedAt = saved['at'] as int?;
    (saved['servers'] as Map<String, Object?>).forEach((server, found) {
      _known[server] = _Server.fromJson(found as Map<String, Object?>);
    });
    _refusedAt.addAll((saved['refused'] as Map).cast<String, int>());
  }

  Future<void> _write() => store.putFileChecks({
    'at': _checkedAt,
    'servers': _known,
    'refused': _refusedAt,
  });

  /// Copies what has too few copies. To call once the data relays were read, or
  /// what another device copied or deleted would be copied again.
  Future<void> run() {
    _isAsked = true;
    return _running ??= _runWhileAsked().whenComplete(() => _running = null);
  }

  Future<void> _runWhileAsked() async {
    while (_isAsked && !_closed) {
      _isAsked = false;
      final transfer = _transfer = FileTransfer();
      try {
        await _run(transfer);
      } on LocalFileException {
        // no room on this device: at the next launch
      } finally {
        transfer.dispose();
      }
    }
  }

  Future<void> _run(FileTransfer transfer) async {
    final listed = await Future.any([
      servers(),
      transfer.stopped.then((_) => const <String>[]),
    ]);
    if (transfer.isStopped) return;
    final keepers = listed.whereNot(_forgets).toList();
    // those that refuse or do not answer leave it on the way
    final free = [
      for (final server in keepers)
        if (!_isRecent(_known[server]?.refusedAt)) server,
    ];
    final isDue = _isDue;
    final copies = this.copies();

    // where the file of each message the user sent is, by server
    final sent = <String, Map<String, String>>{};
    final toCopy = <String, List<String>>{};
    await for (final message in uncopied(all: isDue)) {
      final addresses = _addressesOn(keepers, message);
      _isEnough(addresses.keys)
          ? sent[message.id] = addresses
          : toCopy[message.id] = const [];
    }
    if (transfer.isStopped) return;

    var losing = const <String>{};
    var lost = const <String, Set<String>>{};
    if (isDue) {
      final held = <String, Map<String, String>>{};
      sent.forEach((id, addresses) {
        addresses.forEach((server, url) => (held[server] ??= {})[id] = url);
      });
      copies.forEach((id, copy) {
        for (final server in copy.servers.whereNot(_forgets)) {
          (held[server] ??= {})[id] = copy.urlOn(server);
        }
      });
      (:losing, :lost) = await _check(held, free, transfer);
      if (transfer.isStopped) return;
      await _write();
    }

    for (final id in sent.keys) {
      if (lost.containsKey(id)) toCopy[id] = const [];
    }
    copies.forEach((id, copy) {
      final left = [
        for (final server in copy.servers)
          if (!_forgets(server) && !(lost[id]?.contains(server) ?? false))
            server,
      ];
      if (!_isEnough(left)) toCopy[id] = left;
    });
    _refusedAt.removeWhere((id, _) => !toCopy.containsKey(id));

    var isWhole = true;
    for (final MapEntry(key: id, value: left) in toCopy.entries) {
      if (_isRecent(_refusedAt[id]) && !lost.containsKey(id)) continue;
      if (!await _copy(id, copies[id], left, free, transfer)) isWhole = false;
      if (transfer.isStopped) return;
    }
    // a loss counts once what was lost is back: the next check would find it
    // again and blame the server twice
    if (isDue && isWhole) {
      _checkedAt = _now();
      for (final server in losing) {
        _known[server]!.hasLost = true;
      }
    }
    await _write();
  }

  bool get _isDue {
    final at = _checkedAt;
    if (at == null) return true;
    final isSilent = _known.values.any((server) => server.silentSince != null);
    return _now() - at >= (isSilent ? every ~/ 7 : every).inMilliseconds;
  }

  /// Whether what was refused at [refusedAt] is not to be tried again yet.
  bool _isRecent(int? refusedAt) =>
      refusedAt != null && _now() - refusedAt < every.inMilliseconds;

  bool _forgets(String server) => _known[server]?.forgets ?? false;

  /// Where those of [servers] serve the file of [message], when the user sent
  /// it. What someone else sent leaves its servers when they want.
  Map<String, String> _addressesOn(List<String> servers, ChatMessage message) {
    if (message.sender != me) return const {};
    final file = message.file!;
    return {
      for (final server in servers)
        server: ?[
          file.url,
          ...file.fallbacks,
        ].firstWhereOrNull((url) => url.startsWith('$server/')),
    };
  }

  /// Asks each server for some of what it holds: [held] has the address of each
  /// file there, by message id, the latest first. Gives the servers that lost
  /// some for the first time, and those where the file of each message is no
  /// more, one that is gone included.
  Future<({Set<String> losing, Map<String, Set<String>> lost})> _check(
    Map<String, Map<String, String>> held,
    List<String> free,
    FileTransfer transfer,
  ) async {
    final losing = <String>{};
    final lost = <String, Set<String>>{};
    for (final MapEntry(key: server, value: known) in _known.entries) {
      if (!held.containsKey(server)) known.silentSince = null;
    }
    await Future.wait([
      for (final MapEntry(key: server, value: urls) in held.entries)
        () async {
          final missing = await _missingAmong(urls, transfer);
          if (transfer.isStopped) return;
          final known = _known[server] ??= _Server();
          final Iterable<String> left;
          if (missing == null) {
            free.remove(server);
            final since = known.silentSince ??= _now();
            // a server may only refuse to be read by a web page
            final mayBeGone = !kIsWeb || openServers.contains(server);
            final silence = _now() - since;
            if (!mayBeGone || silence < patience.inMilliseconds) return;
            left = urls.keys;
          } else {
            known.silentSince = null;
            // a message that left meanwhile took its file away
            if (!missing.any(holds)) return;
            if (known.hasLost) {
              known.forgets = true;
              free.remove(server);
              left = urls.keys;
            } else {
              losing.add(server);
              left = missing;
            }
          }
          for (final id in left) {
            (lost[id] ??= {}).add(server);
          }
        }(),
    ]);
    return (losing: losing, lost: lost);
  }

  /// The messages of [urls] whose file is not there any more. Null when the
  /// server does not answer.
  Future<Set<String>?> _missingAmong(
    Map<String, String> urls,
    FileTransfer transfer,
  ) async {
    final ids = urls.keys.toList();
    final recent = ids.take(max(0, ids.length - _oldest)).toList()..shuffle();
    final sample = {...ids.skip(recent.length), ...recent.take(_others)};
    final missing = <String>{};
    Future<void> ask(Iterable<String> ids) async {
      for (final some in ids.slices(_askedAtOnce)) {
        await Future.wait([
          for (final id in some)
            () async {
              final isThere = await requests.has(urls[id]!, transfer: transfer);
              if (!isThere) missing.add(id);
            }(),
        ]);
      }
    }

    try {
      await ask(sample);
      if (missing.isNotEmpty) await ask(ids.whereNot(sample.contains));
    } on Exception {
      if (missing.isEmpty) return null;
    }
    return missing;
  }

  /// Copies the file of the message [id] to as many of [free] as it lacks: it
  /// is on those that are [left], of the copy [known] there is. False when a
  /// server may still take it.
  Future<bool> _copy(
    String id,
    FileCopy? known,
    List<String> left,
    List<String> free,
    FileTransfer transfer,
  ) async {
    final hasLess = left.length < (known?.servers.length ?? 0);
    final sealed = await seal(id, transfer);
    if (sealed == null) {
      // another device of the user may have the file
      if (hasLess && !transfer.isStopped) await save(id, known!.at(left));
      return !transfer.isStopped;
    }
    final (copy, encrypted) = sealed;
    final servers = [...left];
    var mayWork = false;
    try {
      // another device copied it meanwhile
      if (copy.servers.isNotEmpty && copy.sha256 != known?.sha256) return true;
      final untried = [...free];
      while (!transfer.isStopped) {
        final next = _nextOf(untried, servers);
        if (next.isEmpty) break;
        untried.removeWhere(next.contains);
        final results = await upload(next, copy, encrypted, transfer);
        for (final (index, server) in next.indexed) {
          final result = results.elementAtOrNull(index);
          if (result?.success ?? false) {
            servers.add(server);
          } else if (result == null || mayTakeLater(result)) {
            mayWork = true;
            // it is not waited for once per file
            if (result?.statusCode == null) free.remove(server);
          } else if (result.statusCode != 413) {
            // nor sent every file for nothing: some take pictures alone
            (_known[server] ??= _Server()).refusedAt = _now();
            free.remove(server);
          }
        }
      }
    } finally {
      await encrypted.discard();
    }
    if (hasLess || servers.length > left.length) {
      await save(id, copy.at(servers));
    }
    if (transfer.isStopped) return false;
    if (_isEnough(servers)) return true;
    if (!mayWork) _refusedAt[id] = _now();
    return !mayWork;
  }

  /// The servers of [untried] to send a file to at once, when it is on [servers]
  /// already.
  List<String> _nextOf(List<String> untried, List<String> servers) {
    final taken = servers.map(_operatorOf).toSet();
    final next = <String>[];
    for (final server in untried) {
      if (taken.length >= _wanted) break;
      // one key signs for all of them
      final isAlike =
          next.isEmpty ||
          openServers.contains(next.first) == openServers.contains(server);
      if (isAlike && taken.add(_operatorOf(server))) next.add(server);
    }
    return next;
  }

  static bool _isEnough(Iterable<String> servers) =>
      servers.map(_operatorOf).toSet().length >= _wanted;

  /// Who runs [server], as far as its name tells: whoever has the domain.
  static String _operatorOf(String server) {
    final labels = Uri.parse(server).host.split('.');
    return labels.skip(max(0, labels.length - 2)).join('.');
  }

  static int _now() => DateTime.now().millisecondsSinceEpoch;

  /// Stops what is under way.
  Future<void> close() async {
    _closed = true;
    _transfer?.stop();
    await _running;
  }
}
