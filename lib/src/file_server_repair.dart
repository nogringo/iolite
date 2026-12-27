import 'dart:math';

import 'package:collection/collection.dart';
import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';

import 'config.dart';
import 'services.dart';

class NoFileServerWorksException implements Exception {
  const NoFileServerWorksException();

  @override
  String toString() => 'None of the file servers to offer works';
}

/// Takes the file servers that refuse the files of the user off the list of the
/// identity (kind 10063) and puts others in their place, as `RelayRepair` does
/// for the relays.
class FileServerRepair {
  final Session session;
  final List<String> recommended;

  /// Offered when too few of [recommended] work.
  final List<String> others;

  FileServerRepair(
    this.session, {
    this.recommended = defaultBlossomServers,
    this.others = otherBlossomServers,
  });

  /// With as many, a list needs none of [others].
  static const _enough = 2;

  /// One identity signature, or none when another device repaired the list.
  Future<void> repair() async {
    final chat = session.chat!;
    final editor = session.blossomServers!;
    final current = await editor.read();
    chat.useFileServers(current);
    final failing = chat.refusingFileServers;
    if (failing.isEmpty) return;
    final listed = blossomServersOf(current!);
    final servers = listed.whereNot(failing.contains).toList();
    Future<void> add(List<String> offered, {required int upTo}) async {
      for (final server in offered.map(BlossomServerUrl.parse)) {
        if (servers.length >= upTo) return;
        if (!listed.contains(server) && await chat.takesFiles(server)) {
          servers.add(server);
        }
      }
    }

    await add(recommended, upTo: listed.length);
    await add(others, upTo: min(listed.length, _enough));
    if (servers.isEmpty) throw const NoFileServerWorksException();
    await editor.save(current: current, servers: servers);
  }
}
