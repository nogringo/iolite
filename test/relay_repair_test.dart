import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip55/dostr_nip55.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/message_relay_checks.dart';
import 'package:iolite/src/relay_repair.dart';
import 'package:iolite/src/services.dart';

RelayUrl _relay(String name) => RelayUrl.parse('wss://$name.example');

List<RelayUrl> _relays(String names) =>
    names.split(' ').where((name) => name != '').map(_relay).toList();

class _Chat extends ChangeNotifier implements ChatService {
  @override
  List<RelayUrl> identityRelays = const [];
  @override
  List<RelayUrl> dataRelays = const [];
  @override
  Map<RelayUrl, String> messageRelayRefusals = {};
  @override
  Map<RelayUrl, String> dataRelayRefusals = {};
  @override
  Set<RelayUrl> forgetfulDataRelays = {};
  @override
  Set<RelayUrl> goneMessageRelays = {};
  @override
  Set<RelayUrl> goneDataRelays = {};
  @override
  List<NostrSigner> writableKeys = [
    const Bip340SignerFactory().createWithNewKeyPair(),
  ];

  var retries = 0;

  @override
  Future<void> publishDmRelays(List<String> urls) async =>
      identityRelays = urls.map(RelayUrl.parse).toList();

  @override
  void retryMessageRelays() => retries++;

  @override
  Future<void> retryDataRelays() async => retries++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Every relay does its job, but for [bad].
class _Checks implements MessageRelayChecks {
  final asked = <RelayUrl>[];
  var bad = <RelayUrl>[];

  @override
  Future<MessageRelayCheck> check(RelayUrl relay) async {
    asked.add(relay);
    return (
      verdict: bad.contains(relay)
          ? MessageRelayVerdict.exposes
          : MessageRelayVerdict.protects,
      detail: '',
      refusesCalls: false,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements Session {
  @override
  final _Chat chat = _Chat();
  @override
  final _Checks messageRelayChecks = _Checks();
  @override
  NostrSigner account = const Bip340SignerFactory().createWithNewKeyPair();

  @override
  Future<void> setDataRelays(List<RelayUrl> relays) async =>
      chat.dataRelays = relays;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Session session;
  late _Chat chat;
  late RelayRepair repair;

  setUp(() {
    session = _Session();
    chat = session.chat;
    repair = RelayRepair(
      session,
      forMessages: (recommended: _relays('r1 r2'), others: _relays('o1 o2')),
      forData: (recommended: const [], others: const []),
    );
  });

  void refuse(String name, [String reason = 'restricted: members only']) =>
      chat.messageRelayRefusals = {_relay(name): reason};

  test('a relay that refuses gives its place to a recommended one', () async {
    chat.identityRelays = _relays('mine bad');
    refuse('bad');
    await repair.repairMessages();
    expect(chat.identityRelays, _relays('mine r1'));
  });

  test('nor one that shows the messages, nor one that has the data', () async {
    chat
      ..identityRelays = _relays('mine bad')
      ..dataRelays = _relays('r1');
    session.messageRelayChecks.bad = _relays('r2');
    refuse('bad');
    await repair.repairMessages();
    expect(chat.identityRelays, _relays('mine o1'));
  });

  test('the other relays hear nothing while enough are left', () async {
    chat.identityRelays = _relays('r1 r2 bad');
    refuse('bad');
    await repair.repairMessages();
    expect(chat.identityRelays, _relays('r1 r2'));
    expect(session.messageRelayChecks.asked, isEmpty);
  });

  test('a relay taken off does not come back', () async {
    chat.identityRelays = _relays('r1 r2');
    refuse('r1');
    await repair.repairMessages();
    expect(chat.identityRelays, _relays('r2 o1'));
    refuse('o1');
    await repair.repairMessages();
    expect(chat.identityRelays, _relays('r2 o2'));
  });

  test('nothing changes when no relay works', () async {
    chat.identityRelays = _relays('bad');
    session.messageRelayChecks.bad = _relays('r1 r2 o1 o2');
    refuse('bad');
    await expectLater(
      repair.repairMessages(),
      throwsA(isA<NoRelayWorksException>()),
    );
    expect(chat.identityRelays, _relays('bad'));
  });

  test('a relay that failed this once is only asked again', () async {
    chat.identityRelays = _relays('mine busy');
    refuse('busy', 'rate-limited: slow down');
    await repair.repairMessages();
    expect(chat.identityRelays, _relays('mine busy'));
    expect(chat.retries, 1);
  });

  test('neither is one replaced for a signer that did not answer', () async {
    chat.identityRelays = _relays('mine asks');
    refuse('asks', 'auth-required: who are you?');
    session.account = Nip55Signer(
      publicKey: session.account.publicKey,
      signerApp: const Nip55SignerApp(package: 'com.example.signer'),
    );
    await repair.repairMessages();
    expect(chat.identityRelays, _relays('mine asks'));
    expect(chat.retries, 1);

    // a key on this device always answers
    session.account = const Bip340SignerFactory().createWithNewKeyPair();
    await repair.repairMessages();
    expect(chat.identityRelays, _relays('mine r1'));
  });

  test('data relays that all refuse are left to the user', () {
    chat
      ..dataRelays = _relays('a b')
      ..dataRelayRefusals = {_relay('a'): ''};
    expect(repair.canRepairData, isTrue);
    chat.dataRelayRefusals = {_relay('a'): '', _relay('b'): ''};
    expect(repair.canRepairData, isFalse);
    chat
      ..dataRelayRefusals = {_relay('a'): ''}
      ..forgetfulDataRelays = {_relay('b')};
    expect(repair.canRepairData, isFalse);
  });

  test('a data relay that loses the data is taken off too', () async {
    chat
      ..dataRelays = _relays('mine leaky')
      ..forgetfulDataRelays = {_relay('leaky')};
    expect(repair.canRepairData, isTrue);
    await repair.repairData();
    expect(chat.dataRelays, _relays('mine'));
    expect(chat.retries, 0);
  });

  test('a relay that is gone gives its place too', () async {
    chat
      ..identityRelays = _relays('mine gone')
      ..goneMessageRelays = {_relay('gone')};
    await repair.repairMessages();
    expect(chat.identityRelays, _relays('mine r1'));

    chat
      ..dataRelays = _relays('data gone')
      ..goneDataRelays = {_relay('gone')};
    expect(repair.canRepairData, isTrue);
    await repair.repairData();
    expect(chat.dataRelays, _relays('data'));
    expect(chat.retries, 0);
  });

  test('data relays that are all gone are left to the user', () {
    chat
      ..dataRelays = _relays('a b')
      ..dataRelayRefusals = {_relay('a'): ''}
      ..goneDataRelays = {_relay('b')};
    expect(repair.canRepairData, isFalse);
  });
}
