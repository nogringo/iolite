import 'dart:typed_data';

import 'package:dostr_core/dostr_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_devices.dart';
import 'fake_blossom.dart';
import 'local_files.dart';

const _pictures = 'https://pictures.test';

void main() {
  useChatDevices();

  final photo = Uint8List.fromList(List.generate(5000, (i) => i % 251));

  setUp(() async {
    blossom = FakeBlossom([_pictures, serverOne, serverTwo]);
    blossom.picturesOnly.add(_pictures);
    relay.publish(
      await alice.sign(
        Nip01Event(
          pubkey: alice.publicKey,
          kind: 10063,
          tags: const [
            ['server', '$_pictures/'],
            ['server', serverOne],
          ],
          content: '',
        ),
      ),
    );
  });

  List<String> uploads() => [
    for (final request in blossom.requests)
      if (request.startsWith('PUT')) request,
  ];

  Future<void> send(Device device) =>
      device.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');

  test('a server says that it takes pictures alone before any file is sent, '
      'and the next launch knows it at once', () async {
    blossom.telling.addAll([_pictures, serverOne]);
    final store = newStore();
    final a = await open(identity: alice, dataKeys: [aliceData], store: store);
    await until(() => a.chat.refusingFileServers.isNotEmpty);
    expect(a.chat.refusingFileServers, {_pictures});
    expect(uploads(), isEmpty);
    expect(blossom.authorizations, isEmpty);
    await devices.removeLast().close();

    blossom.isDown = true;
    final again = await open(
      identity: alice,
      dataKeys: [aliceData],
      store: store,
    );
    await until(() => again.chat.refusingFileServers.isNotEmpty);
  });

  test('others only tell when they get a file, until they take one', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await until(
      () => blossom.requests.where((r) => r.startsWith('HEAD')).length == 2,
    );
    expect(a.chat.refusingFileServers, isEmpty);
    await send(a);
    await until(() => a.chat.refusingFileServers.isNotEmpty);
    expect(a.chat.refusingFileServers, {_pictures});

    blossom.picturesOnly.clear();
    await send(a);
    await until(() => a.chat.refusingFileServers.isEmpty);
  });

  test('a server that refuses for another reason may take the next '
      'file', () async {
    blossom.picturesOnly.clear();
    blossom.refusing.add(_pictures);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await send(a);
    blossom.refusing.clear();
    blossom.maxSizes[_pictures] = 100;
    await send(a);
    blossom.silent.add(_pictures);
    await send(a);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(a.chat.refusingFileServers, isEmpty);
  });

  test('a server is tried with a file that it drops then', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    expect(await a.chat.takesFiles(serverTwo), isTrue);
    expect(uploads(), ['PUT $serverTwo/upload']);
    await until(() => blossom.blobs[serverTwo]!.isEmpty);
    final signers = blossom.authorizations.map((event) => event['pubkey']);
    expect(signers.toSet(), hasLength(1));
    expect(signers, isNot(contains(alice.publicKey)));
    expect(signers, isNot(contains(aliceData.publicKey)));

    expect(await a.chat.takesFiles(_pictures), isFalse);
    blossom.silent.add(serverTwo);
    expect(await a.chat.takesFiles(serverTwo), isFalse);
  });
}
