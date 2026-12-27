import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/file_server_repair.dart';
import 'package:iolite/src/server_list_editor.dart';
import 'package:iolite/src/services.dart';

String _server(String name) => 'https://$name.example';

List<String> _servers(String names) => names.split(' ').map(_server).toList();

Nip01Event? _list(String names) => names == ''
    ? null
    : Nip01Event(
        pubkey: '0' * 64,
        kind: 10063,
        tags: [
          for (final server in _servers(names)) ['server', server],
        ],
        content: '',
      );

class _Chat extends ChangeNotifier implements ChatService {
  List<String> listed = const [];

  /// Those that refuse the files, and those found to work when tried.
  var refusing = const <String>[];
  var working = const <String>[];
  final tried = <String>[];

  @override
  Set<String> get refusingFileServers =>
      listed.where(refusing.contains).toSet();

  @override
  void useFileServers(Nip01Event? list) =>
      listed = [if (list != null) ...blossomServersOf(list)];

  @override
  Future<bool> takesFiles(String server) async {
    tried.add(server);
    return working.contains(server);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Editor implements ServerListEditor {
  final _Chat chat;
  Nip01Event? list;
  var isSilent = false;
  var signatures = 0;

  _Editor(this.chat);

  @override
  Future<Nip01Event?> read() async => isSilent
      ? throw const ServerListNotReadException('wss://relay.test: timeout')
      : list;

  @override
  Future<Nip01Event> save({
    required Nip01Event? current,
    required List<String> servers,
  }) async {
    expect(current, same(list));
    signatures++;
    final saved = list = Nip01Event(
      pubkey: '0' * 64,
      kind: 10063,
      tags: [
        for (final server in servers) ['server', server],
      ],
      content: '',
    );
    chat.useFileServers(saved);
    return saved;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements Session {
  @override
  final _Chat chat = _Chat();
  @override
  late final _Editor blossomServers = _Editor(chat);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Session session;
  late _Chat chat;
  late _Editor editor;
  late FileServerRepair repair;

  setUp(() {
    session = _Session();
    chat = session.chat..working = _servers('r1 r2 o1 o2');
    editor = session.blossomServers;
    repair = FileServerRepair(
      session,
      recommended: _servers('r1 r2'),
      others: _servers('o1 o2'),
    );
  });

  void given(String names, {required String refusing}) {
    editor.list = _list(names);
    chat
      ..refusing = _servers(refusing)
      ..useFileServers(editor.list);
  }

  test('a server that refuses the files gives its place to a recommended one, '
      'for one signature', () async {
    given('pictures r1', refusing: 'pictures');
    await repair.repair();
    expect(chat.listed, _servers('r1 r2'));
    expect(chat.tried, _servers('r2'));
    expect(editor.signatures, 1);
  });

  test('the one server of a list too', () async {
    given('pictures', refusing: 'pictures');
    await repair.repair();
    expect(chat.listed, _servers('r1'));
  });

  test('to another one when no recommended one works', () async {
    chat.working = _servers('o2');
    given('pictures mine', refusing: 'pictures');
    await repair.repair();
    expect(chat.listed, _servers('mine o2'));
  });

  test('the others hear nothing while enough are left', () async {
    given('r1 r2 pictures', refusing: 'pictures');
    await repair.repair();
    expect(chat.listed, _servers('r1 r2'));
    expect(chat.tried, isEmpty);
  });

  test('nothing changes when none works', () async {
    chat.working = const [];
    given('pictures', refusing: 'pictures');
    await expectLater(
      repair.repair(),
      throwsA(isA<NoFileServerWorksException>()),
    );
    expect(chat.listed, _servers('pictures'));
    expect(editor.signatures, 0);
  });

  test('nor when the list could not be read', () async {
    given('pictures r1', refusing: 'pictures');
    editor.isSilent = true;
    await expectLater(
      repair.repair(),
      throwsA(isA<ServerListNotReadException>()),
    );
    expect(chat.listed, _servers('pictures r1'));
    expect(editor.signatures, 0);
  });

  test('a list that another device repaired is taken as it is', () async {
    given('pictures r1', refusing: 'pictures');
    for (final now in ['r1 r2', '']) {
      editor.list = _list(now);
      await repair.repair();
      expect(chat.listed, now == '' ? isEmpty : _servers(now));
    }
    expect(chat.tried, isEmpty);
    expect(editor.signatures, 0);
  });
}
