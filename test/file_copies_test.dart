import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/file_servers.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/data_keys/data_events.dart';
import 'package:iolite/src/delays.dart';
import 'package:iolite/src/storage/local_store.dart';

import 'chat_devices.dart';
import 'fake_blossom.dart';
import 'local_files.dart';
import 'quick_delays.dart';

const _factory = Bip340SignerFactory();
const _inboxOfAlice = 'https://inbox.alice.test';
const _inboxOfBob = 'https://inbox.bob.test';
const _keepers = [serverOne, serverTwo, serverThree];

/// As in the app, where a file is not tried again at each launch.
const _slowChecks = Delays(
  state: Duration(milliseconds: 100),
  fileCheck: Duration(days: 7),
);

void main() {
  useChatDevices();

  final photo = Uint8List.fromList(List.generate(5000, (i) => i % 251));

  /// The two inbox servers, which forget, and those that keep files.
  void withInboxServers() =>
      blossom = FakeBlossom([serverOne, serverTwo, _inboxOfAlice, _inboxOfBob]);

  Future<void> receiveFilesOn(NostrSigner user, String server) async =>
      relay.publish(
        await user.sign(
          Nip01Event(
            pubkey: user.publicKey,
            kind: kInboxServersKind,
            tags: [
              ['server', server],
            ],
            content: '',
          ),
        ),
      );

  Future<Device> openAlice({
    LocalStore? store,
    Delays delays = quickDelays,
    bool copies = true,
  }) => open(
    identity: alice,
    dataKeys: [aliceData],
    store: store,
    delays: delays,
    copyWait: copies ? Duration.zero : const Duration(minutes: 1),
  );

  Future<Device> openBob({LocalStore? store, bool copies = true}) => open(
    identity: bob,
    dataKeys: [bobData],
    store: store,
    copyWait: copies ? Duration.zero : const Duration(minutes: 1),
  );

  /// The hashes of the files on each server that keeps them.
  Map<String, Set<String>> kept() => {
    for (final server in _keepers) server: {...?blossom.blobs[server]?.keys},
  };

  Future<void> settled() =>
      Future<void>.delayed(const Duration(milliseconds: 700));

  Future<ChatMessage> firstOf(Device device) async {
    await until(() => device.chat.conversations.isNotEmpty);
    return device.chat.conversations.single.last!;
  }

  List<Nip01Event> statesOf(NostrSigner dataKey) => [
    for (final event in dataOf(relay, dataKey.publicKey))
      if (event.kind == kDataStateKind) event,
  ];

  test('a new device opens what was sent and received once the inbox servers '
      'forgot it, and asks the identity nothing', () async {
    withInboxServers();
    await receiveFilesOn(alice, _inboxOfAlice);
    await receiveFilesOn(bob, _inboxOfBob);
    final a = await openAlice();
    final b = await openBob();
    await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
    final received = await firstOf(b);
    b.chat.accept(b.chat.conversations.single);
    expect(await b.chat.openBytes(received), photo);
    await until(
      () => kept()[serverOne]!.length == 2 && kept()[serverTwo]!.length == 2,
    );
    expect(
      kept()[serverOne],
      isNot(contains(received.file!.sha256)),
      reason: 'the other would know that the user kept it',
    );
    await until(
      () => statesOf(aliceData).isNotEmpty && statesOf(bobData).length >= 2,
    );

    blossom.blobs[_inboxOfBob]!.clear();
    blossom.authorizations.clear();
    for (final device in [
      await openAlice(copies: false),
      await openBob(copies: false),
    ]) {
      final message = await firstOf(device);
      await settled();
      expect(await device.chat.openBytes(message), photo);
    }
    expect(blossom.authorizations, isEmpty);
  });

  test('a file the user sent to two servers that keep it has no other '
      'copy, until one of them loses it', () async {
    final store = newStore();
    final a = await openAlice(store: store);
    await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
    final hash = (await firstOf(a)).file!.sha256!;
    await settled();
    expect(kept()[serverOne], {hash});
    expect(kept()[serverTwo], {hash});
    await devices.removeLast().close();

    blossom.blobs[serverTwo]!.clear();
    await openAlice(store: store);
    await until(() => kept()[serverTwo]!.length == 1);
    final copy = kept()[serverTwo]!.single;
    expect(copy, isNot(hash));
    expect(kept()[serverOne], {hash, copy});
  });

  test('a server that lost a copy gets it again, and one that loses it once '
      'more is left for another', () async {
    withInboxServers();
    blossom.blobs[serverThree] = {};
    await receiveFilesOn(bob, _inboxOfBob);
    final store = newStore();
    await openAlice(store: store);
    await devices.single.chat.sendBytes(
      {bob.publicKey},
      photo,
      mimeType: 'image/png',
    );
    await until(
      () => kept()[serverOne]!.length == 1 && kept()[serverTwo]!.length == 1,
    );
    final copies = kept();
    expect(copies[serverThree], isEmpty);
    await settled();

    for (final lossIsForgiven in [true, false]) {
      await devices.removeLast().close();
      blossom.blobs[serverOne]!.clear();
      await openAlice(store: store);
      final next = lossIsForgiven ? serverOne : serverThree;
      await until(() => kept()[next]!.isNotEmpty);
      expect(kept()[next], copies[serverOne], reason: 'the same file');
      await settled();
    }
    expect(kept()[serverOne], isEmpty);
    expect(kept()[serverTwo], copies[serverTwo]);
  });

  test('a device that never had a file makes up for a server that is '
      'gone', () async {
    withInboxServers();
    blossom.blobs[serverThree] = {};
    await receiveFilesOn(bob, _inboxOfBob);
    final a = await openAlice();
    await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
    await until(() => kept()[serverTwo]!.isNotEmpty);
    final copies = kept();
    await settled();
    await devices.removeLast().close();

    blossom.silent.add(serverOne);
    blossom.blobs[_inboxOfBob]!.clear();
    final next = await openAlice();
    await until(() => kept()[serverThree]!.isNotEmpty);
    expect(kept()[serverThree], copies[serverTwo]);
    expect(next.chat.openedFile(await firstOf(next)), isNull);
  });

  test(
    'an old file opens from its copy though the message comes first',
    () async {
      withInboxServers();
      await receiveFilesOn(bob, _inboxOfBob);
      final sealed = referenceAesGcm(
        encrypt: true,
        data: photo,
        key: Uint8List(32),
        nonce: Uint8List(12),
      );
      final hash = sha256.convert(sealed).toString();
      blossom.blobs[_inboxOfBob]![hash] = sealed;
      final old = DateTime.now().subtract(const Duration(days: 60));
      final rumor = Nip01Event(
        pubkey: alice.publicKey,
        kind: kFileMessageKind,
        tags: [
          ['p', bob.publicKey],
          ['file-type', 'image/png'],
          ['encryption-algorithm', 'aes-gcm'],
          ['decryption-key', '00' * 32],
          ['decryption-nonce', '00' * 12],
          ['x', hash],
        ],
        content: '$_inboxOfBob/$hash',
        createdAt: old.millisecondsSinceEpoch ~/ 1000,
      );
      relay.publish(
        await sealData(
          bobData,
          kind: kDataRecordKind,
          content: {'rumor': rumor.toJson()},
          createdAt: rumor.createdAt,
        ),
      );
      final b = await openBob();
      final message = await firstOf(b);
      b.chat.accept(b.chat.conversations.single);
      expect(await b.chat.openBytes(message), photo);
      await until(() => kept()[serverTwo]!.isNotEmpty);
      await until(() => statesOf(bobData).length == 2);
      blossom.blobs[_inboxOfBob]!.clear();
      blossom.authorizations.clear();

      final later = await open(
        identity: bob,
        dataKeys: [bobData],
        dataRelays: const [],
      );
      final opening = later.chat.openBytes(message);
      later.chat.setDataRelays([RelayUrl.parse(relay.url)]);
      expect(await opening, photo);
      expect(blossom.authorizations, isEmpty);
    },
  );

  test('a server that only the user lists comes first, and knows a data '
      'key', () async {
    withInboxServers();
    const own = 'https://files.alice.test';
    blossom.blobs[own] = {};
    await receiveFilesOn(bob, _inboxOfBob);
    relay.publish(
      await alice.sign(
        Nip01Event(
          pubkey: alice.publicKey,
          kind: 10063,
          tags: [
            ['server', own],
          ],
          content: '',
        ),
      ),
    );
    final a = await openAlice();
    await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
    await until(() => kept()[serverOne]!.isNotEmpty);
    expect(blossom.blobs[own]!.keys, kept()[serverOne]);
    expect(kept()[serverTwo], isEmpty);
    expect(
      {
        for (final event in blossom.authorizations)
          for (final tag in event['tags']! as List)
            if ((tag as List).first == 'server') tag[1]: event['pubkey'],
      },
      allOf(
        containsPair('files.alice.test', aliceData.publicKey),
        containsPair('blossom.one.test', isNot(aliceData.publicKey)),
      ),
    );
  });

  test('two devices that copy one file at once leave one copy', () async {
    withInboxServers();
    await receiveFilesOn(bob, _inboxOfBob);
    final a = await openAlice(copies: false);
    final one = await openBob();
    final two = await openBob();
    await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
    await firstOf(one);
    one.chat.accept(one.chat.conversations.single);
    await firstOf(two);
    await settled();
    await Future.wait([
      for (final device in [one, two])
        device.chat.openBytes(device.chat.conversations.single.last!),
    ]);
    await until(() => kept()[serverOne]!.isNotEmpty);
    await settled();
    await until(
      () => kept()[serverOne]!.length == 1 && kept()[serverTwo]!.length == 1,
    );
    expect(kept()[serverOne], kept()[serverTwo]);

    final later = await openBob(copies: false);
    final message = await firstOf(later);
    await settled();
    blossom.blobs[_inboxOfBob]!.clear();
    expect(await later.chat.openBytes(message), photo);
  });

  test('the copy of a file leaves with its message', () async {
    withInboxServers();
    await receiveFilesOn(bob, _inboxOfBob);
    final a = await openAlice(copies: false);
    final b = await openBob();
    await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
    final received = await firstOf(b);
    b.chat.accept(b.chat.conversations.single);
    await b.chat.openBytes(received);
    await until(() => kept()[serverTwo]!.isNotEmpty);
    await until(() => statesOf(bobData).length == 2);

    await b.chat.removeMessages([received.id]);
    await until(() => kept()[serverOne]!.isEmpty && kept()[serverTwo]!.isEmpty);
    await until(() => statesOf(bobData).length == 1);
    expect(blossom.blobs[_inboxOfBob], isNotEmpty);
  });

  test('the copy of a file written ahead of the clock leaves with its message '
      'too', () async {
    withInboxServers();
    await receiveFilesOn(bob, _inboxOfBob);
    final a = await openAlice(copies: false);
    final b = await openBob();
    await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
    final received = await firstOf(b);
    b.chat.accept(b.chat.conversations.single);
    await b.chat.openBytes(received);
    await until(() => statesOf(bobData).length == 2);

    final name = fileCopyOf(received.id);
    for (final state in statesOf(bobData)) {
      final content = (await openData(bobData, state))!;
      if (content['name'] != name) continue;
      final ahead = await sealData(
        bobData,
        kind: kDataStateKind,
        tags: state.tags,
        content: content,
        createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 60,
      );
      relay.publish(ahead);
      await b.chat.receive(ahead);
    }

    await b.chat.removeMessages([received.id]);
    await until(() => statesOf(bobData).length == 1);
    final left = await openData(bobData, statesOf(bobData).single);
    expect(left!['name'], isNot(name));
  });

  test('what a stranger sent and what disappears have no copy', () async {
    withInboxServers();
    await receiveFilesOn(alice, _inboxOfAlice);
    await receiveFilesOn(bob, _inboxOfBob);
    final a = await openAlice();
    final b = await openBob();
    final conversation = a.chat.conversationWith({bob.publicKey});
    a.chat.setDisappearAfter(conversation.id, 3600);
    await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
    expect(await b.chat.openBytes(await firstOf(b)), photo);
    await settled();
    b.chat.accept(b.chat.conversations.single);
    await settled();
    expect(kept().values.expand((hashes) => hashes), isEmpty);

    a.chat.setDisappearAfter(conversation.id, 0);
    final carol = _factory.createWithNewKeyPair();
    (await relayListsOf(relay, carol)).forEach(relay.publish);
    await receiveFilesOn(carol, 'https://inbox.carol.test');
    blossom.blobs['https://inbox.carol.test'] = {};
    final c = await open(
      identity: carol,
      dataKeys: [_factory.createWithNewKeyPair()],
      copyWait: Duration.zero,
    );
    await b.chat.sendBytes({carol.publicKey}, photo, mimeType: 'image/png');
    expect(await c.chat.openBytes(await firstOf(c)), photo);
    await until(() => kept()[serverTwo]!.isNotEmpty);
    await settled();
    expect(kept()[serverOne], hasLength(1), reason: 'only that of the sender');
    c.chat.accept(c.chat.conversations.single);
    await until(() => kept()[serverOne]!.length == 2);
  });

  for (final (reason, refuse) in [
    ('takes no such file', () => blossom.refusing.add(serverTwo)),
    ('takes none of its size', () => blossom.maxSizes[serverTwo] = 1000),
  ]) {
    test('a server that $reason is not asked again at each launch', () async {
      withInboxServers();
      await receiveFilesOn(bob, _inboxOfBob);
      refuse();
      final store = newStore();
      final a = await openAlice(store: store, delays: _slowChecks);
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      await until(() => kept()[serverOne]!.isNotEmpty);
      await settled();
      await devices.removeLast().close();

      blossom.requests.clear();
      await openAlice(store: store, delays: _slowChecks);
      await settled();
      expect(blossom.requests, isEmpty);
    });
  }

  test('a server that refuses a file is not sent the next ones', () async {
    withInboxServers();
    blossom.blobs[serverThree] = {};
    blossom.refusing.add(serverOne);
    await receiveFilesOn(bob, _inboxOfBob);
    final a = await openAlice(delays: _slowChecks);
    for (final count in [1, 2]) {
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      await until(
        () =>
            kept()[serverTwo]!.length == count &&
            kept()[serverThree]!.length == count,
      );
      await settled();
    }
    final sent = blossom.requests.where((r) => r == 'PUT $serverOne/upload');
    expect(sent, hasLength(1));
  });

  test('an account that is deleted takes its copies away', () async {
    withInboxServers();
    await receiveFilesOn(bob, _inboxOfBob);
    final a = await openAlice();
    await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
    await until(() => kept()[serverTwo]!.isNotEmpty);
    await settled();

    await a.chat.deleteOwnFiles(limit: const Duration(seconds: 5));
    expect(kept().values.expand((hashes) => hashes), isEmpty);
    expect(blossom.blobs[_inboxOfBob], isNotEmpty);
  });
}
