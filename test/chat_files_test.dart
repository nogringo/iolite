import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/file_servers.dart';
import 'package:iolite/src/chat/file_transfer.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/storage/local_file.dart';
import 'package:iolite/src/storage/local_store.dart';

import 'chat_devices.dart';
import 'fake_blossom.dart';
import 'local_files.dart';

const _factory = Bip340SignerFactory();

/// Where iolite-server keeps files.
const _serverOfIolite = 'https://iolite.test';

/// Where Bob receives the files sent to him.
const _inboxOfBob = 'https://inbox.bob.test';

void main() {
  useChatDevices();

  group('files', () {
    final photo = Uint8List.fromList(List.generate(5000, (i) => i % 251));

    Future<Nip01Event> serverList(NostrSigner user, List<String> servers) =>
        user.sign(
          Nip01Event(
            pubkey: user.publicKey,
            kind: 10063,
            tags: [
              for (final server in servers) ['server', server],
            ],
            content: '',
          ),
        );

    test('a file is uploaded encrypted, by a key made for it', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);

      await a.chat.sendBytes(
        {bob.publicKey},
        photo,
        mimeType: 'image/png',
        width: 40,
        height: 30,
      );

      await until(() => b.chat.conversations.isNotEmpty);
      final received = b.chat.conversations.single.last!;
      final file = received.file!;
      expect(received.rumor.kind, kFileMessageKind);
      expect(received.sender, alice.publicKey);
      expect(file.mimeType, 'image/png');
      expect((file.width, file.height), (40, 30));
      expect(file.url, '$serverOne/${file.sha256}');
      expect(file.fallbacks, ['$serverTwo/${file.sha256}']);
      expect(await b.chat.openBytes(received), photo);

      final stored = blossom.blobs[serverOne]![file.sha256]!;
      expect(stored.length, photo.length + 16);
      expect(stored.sublist(0, photo.length), isNot(photo));
      expect(file.size, stored.length);
      expect(
        blossom.uploaders[file.sha256],
        isNot(anyOf(alice.publicKey, aliceData.publicKey)),
      );
    });

    test('another device opens a sent file with the data key alone', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      expect(
        await a.chat.openedBytes(a.chat.conversations.single.last!),
        photo,
      );

      final other = await open(identity: alice, dataKeys: [aliceData]);
      await until(() => other.chat.conversations.isNotEmpty);
      final copy = other.chat.conversations.single.last!;
      expect(other.chat.openedFile(copy), isNull);
      expect(await other.chat.openBytes(copy), photo);
      expect(wrapsFor(relay, alice.publicKey), isEmpty);
    });

    test('a file goes to the Blossom servers the identity lists', () async {
      relay.publish(await serverList(alice, [serverTwo]));
      final a = await open(identity: alice, dataKeys: [aliceData]);

      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');

      final file = a.chat.conversations.single.last!.file!;
      expect(file.url, '$serverTwo/${file.sha256}');
      expect(file.fallbacks, isEmpty);
      expect(blossom.blobs[serverOne], isEmpty);
    });

    test('a file no server took is not sent', () async {
      blossom.refusing.addAll([serverOne, serverTwo]);
      final a = await open(identity: alice, dataKeys: [aliceData]);

      await expectLater(
        a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png'),
        throwsA(
          isA<ChatFileException>()
              .having((e) => e.problem, 'problem', ChatFileProblem.notUploaded)
              .having((e) => e.details, 'details', contains('not on the list')),
        ),
      );
      expect(a.chat.conversations, isEmpty);
      expect(wrapsFor(relay, bob.publicKey), isEmpty);
    });

    test('a file over the limit is refused before it is read', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await expectLater(
        a.chat.sendBytes(
          {bob.publicKey},
          Uint8List(kMaxFileBytes + 1),
          mimeType: 'application/pdf',
        ),
        throwsA(
          isA<ChatFileException>().having(
            (e) => e.problem,
            'problem',
            ChatFileProblem.tooLarge,
          ),
        ),
      );
      expect(blossom.blobs[serverOne], isEmpty);
    });

    test('servers that take no file this large say so before it is '
        'uploaded', () async {
      blossom
        ..maxSizes[serverOne] = 1000000
        ..maxSizes[serverTwo] = 1000000;
      final a = await open(identity: alice, dataKeys: [aliceData]);

      await expectLater(
        a.chat.sendBytes(
          {bob.publicKey},
          Uint8List(2000000),
          mimeType: 'video/mp4',
        ),
        throwsA(
          isA<ChatFileException>()
              .having(
                (e) => e.problem,
                'problem',
                ChatFileProblem.tooLargeForServers,
              )
              .having(
                (e) => e.details,
                'details',
                'one.blossom.test, two.blossom.test',
              ),
        ),
      );
      expect(
        blossom.requests.where((request) => request.startsWith('PUT')),
        isEmpty,
      );
      expect(a.chat.conversations, isEmpty);
    });

    test('a file the user stops on its way is not sent, and leaves its '
        'servers', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final transfer = FileTransfer();
      blossom.holding = Completer();
      final sending = a.chat.sendBytes(
        {bob.publicKey},
        photo,
        mimeType: 'image/png',
        transfer: transfer,
      );
      final isStopped = expectLater(
        sending,
        throwsA(
          isA<ChatFileException>().having(
            (e) => e.problem,
            'problem',
            ChatFileProblem.stopped,
          ),
        ),
      );
      await until(() => blossom.requests.any((r) => r.startsWith('PUT')));
      final conversation = a.chat.conversations.single;
      final pending = a.chat.pendingFilesOf(conversation).single;
      expect(pending.transfer, same(transfer));

      await a.chat.cancelFile(pending);
      await isStopped;
      expect(a.chat.conversations, isEmpty);
      expect(await a.chat.store.pendingFiles(newKey: () => ''), isEmpty);
      blossom.holding!.complete();
      await until(
        () => blossom.requests.any((r) => r.startsWith('DELETE $serverOne')),
      );
      expect(wrapsFor(relay, bob.publicKey), isEmpty);
    });

    test('a file is not downloaded by who just sent it', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final opened = <Uint8List>[];
      // as a bubble does, as soon as the message shows
      void openWhenShown() {
        final message = a.chat.conversations.firstOrNull?.last;
        if (message == null || opened.isNotEmpty) return;
        a.chat.removeListener(openWhenShown);
        a.chat.openBytes(message).then(opened.add);
      }

      a.chat.addListener(openWhenShown);
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      await until(() => opened.isNotEmpty);
      expect(opened.single, photo);
      expect(blossom.requests.where((r) => r.startsWith('GET')), isEmpty);
    });

    test('a download says how far it is, and can be stopped then asked '
        'again', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      await until(() => b.chat.conversations.isNotEmpty);
      final received = b.chat.conversations.single.last!;
      expect(b.chat.openingOf(received), isNull);

      blossom.holding = Completer();
      final isStopped = expectLater(
        b.chat.openFile(received),
        throwsA(
          isA<ChatFileException>().having(
            (e) => e.problem,
            'problem',
            ChatFileProblem.stopped,
          ),
        ),
      );
      final asked = blossom.requests.length;
      await until(() => blossom.requests.length > asked);
      b.chat.openingOf(received)!.stop();
      await isStopped;
      expect(b.chat.openingOf(received), isNull);

      blossom.holding!.complete();
      blossom.holding = null;
      final opening = b.chat.openBytes(received);
      final values = <double?>[];
      final transfer = b.chat.openingOf(received)!;
      transfer.addListener(() => values.add(transfer.value));
      expect(await opening, photo);
      expect(values, contains(1.0));
    });

    /// A photo Alice sent to Bob, that one server has.
    Future<(Device, ChatMessage)> receivedByBob() async {
      relay.publish(await serverList(alice, [serverOne]));
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      await until(() => b.chat.conversations.isNotEmpty);
      return (b, b.chat.conversations.single.last!);
    }

    Matcher failsAs(ChatFileProblem problem) => throwsA(
      isA<ChatFileException>().having((e) => e.problem, 'problem', problem),
    );

    test('a download that was cut goes on from where it was', () async {
      final (b, received) = await receivedByBob();
      // its server is asked by the hash, by the link, then as one of Alice
      blossom.cuts.addAll([1000, 500, 0]);
      await expectLater(
        b.chat.openFile(received),
        failsAs(ChatFileProblem.notFound),
      );
      expect(blossom.resumedAt, [1000, 1500]);

      expect(await b.chat.openBytes(received), photo);
      expect(blossom.resumedAt, [1000, 1500, 1500]);
    });

    test('a download the user stopped goes on from where it was', () async {
      final (b, received) = await receivedByBob();
      blossom.cuts.add(2000);
      final opening = b.chat.openFile(received);
      final transfer = b.chat.openingOf(received)!;
      transfer.addListener(transfer.stop);
      await expectLater(opening, failsAs(ChatFileProblem.stopped));
      expect(blossom.resumedAt, isEmpty);

      expect(await b.chat.openBytes(received), photo);
      expect(blossom.resumedAt, [2000]);
    });

    test('a download starts again when what came before the cut was something '
        'else', () async {
      final (b, received) = await receivedByBob();
      final blobs = blossom.blobs[serverOne]!;
      final hash = received.file!.sha256!;
      final blob = blobs[hash]!;
      blobs[hash] = Uint8List(blob.length);
      blossom.cuts.addAll([1000, 0, 0]);
      await expectLater(
        b.chat.openFile(received),
        failsAs(ChatFileProblem.notFound),
      );

      blobs[hash] = blob;
      expect(await b.chat.openBytes(received), photo);
    });

    test('a file a server swapped does not open', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      await until(() => b.chat.conversations.isNotEmpty);
      final received = b.chat.conversations.single.last!;

      final hash = received.file!.sha256!;
      for (final server in [serverOne, serverTwo]) {
        blossom.blobs[server]![hash] = Uint8List(photo.length + 16);
      }
      await expectLater(
        b.chat.openBytes(received),
        throwsA(isA<ChatFileException>()),
      );
      expect(b.chat.openedFile(received), isNull);
    });

    test('a file that left its url is read from another server', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      await until(() => b.chat.conversations.isNotEmpty);
      final received = b.chat.conversations.single.last!;

      blossom.blobs[serverOne]!.clear();
      expect(await b.chat.openBytes(received), photo);
    });

    test('a file from another client opens, its key in base64', () async {
      final key = Uint8List.fromList(List.generate(32, (i) => i));
      final nonce = Uint8List.fromList(List.generate(16, (i) => 255 - i));
      final encrypted = referenceAesGcm(
        encrypt: true,
        data: photo,
        key: key,
        nonce: nonce,
      );
      final hash = '${sha256.convert(encrypted)}';
      blossom.blobs[serverTwo]![hash] = encrypted;
      final wrap =
          await GiftWrap(
            signer: () => bob,
            eventVerifier: Bip340EventVerifier(),
            signerFactory: _factory,
          ).toGiftWrap(
            rumor: Nip01Event(
              pubkey: bob.publicKey,
              kind: kFileMessageKind,
              tags: [
                ['p', alice.publicKey],
                ['file-type', 'application/pdf'],
                ['encryption-algorithm', 'aes-gcm'],
                ['decryption-key', base64.encode(key)],
                ['decryption-nonce', base64.encode(nonce)],
                ['x', hash],
              ],
              content: '$serverTwo/$hash.pdf',
            ),
            recipientPubkey: alice.publicKey,
          );
      relay.publish(wrap);

      final a = await open(identity: alice, dataKeys: [aliceData]);
      await until(() => a.chat.conversations.isNotEmpty);
      final received = a.chat.conversations.single.last!;
      expect(received.file!.isPdf, isTrue);
      expect(await a.chat.openBytes(received), photo);
    });

    test('a file with an algorithm iolite does not have stays a link', () {
      final message = ChatMessage.fromRumor(
        Nip01Event(
          pubkey: bob.publicKey,
          kind: kFileMessageKind,
          tags: [
            ['p', alice.publicKey],
            ['file-type', 'image/png'],
            ['encryption-algorithm', 'chacha20'],
            ['decryption-key', '00' * 32],
            ['decryption-nonce', '00' * 12],
          ],
          content: 'https://example.com/file',
        ),
      );
      expect(message.file, isNull);
      expect(message.content, 'https://example.com/file');
    });

    test('the file of a message that disappeared leaves its servers', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final conversation = a.chat.conversationWith({bob.publicKey});
      a.chat.setDisappearAfter(conversation.id, 2);

      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      final sent = conversation.last!;
      expect(blossom.blobs[serverOne], isNotEmpty);
      expect(blossom.blobs[serverTwo], isNotEmpty);

      await until(() => conversation.messages.isEmpty);
      expect(a.chat.openedFile(sent), isNull);
      await until(
        () =>
            blossom.blobs[serverOne]!.isEmpty &&
            blossom.blobs[serverTwo]!.isEmpty,
      );
    });

    test('the file of a deleted message leaves its servers', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final conversation = a.chat.conversationWith({bob.publicKey});
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      final sent = conversation.last!;
      expect(blossom.blobs[serverOne], isNotEmpty);

      await expectLater(a.chat.editMessage(sent, 'x'), throwsArgumentError);
      await a.chat.deleteMessage(sent);
      expect(conversation.messages, isEmpty);
      expect(a.chat.openedFile(sent), isNull);
      await until(
        () =>
            blossom.blobs[serverOne]!.isEmpty &&
            blossom.blobs[serverTwo]!.isEmpty,
      );
    });
  });

  group('files kept and sent for their readers', () {
    final photo = Uint8List.fromList(List.generate(5000, (i) => i % 251));
    final other = Uint8List.fromList(List.generate(3000, (i) => i % 97));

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

    setUp(() {
      blossom = FakeBlossom([serverOne, serverTwo, _serverOfIolite]);
    });

    test('an opened file stays on the device, and leaves with its '
        'message', () async {
      final store = newStore();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      var b = await open(identity: bob, dataKeys: [bobData], store: store);
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      await until(() => b.chat.conversations.isNotEmpty);
      expect(await b.chat.openBytes(b.chat.conversations.single.last!), photo);
      await devices.removeLast().close();

      for (final blobs in blossom.blobs.values) {
        blobs.clear();
      }
      blossom.requests.clear();
      b = await open(identity: bob, dataKeys: [bobData], store: store);
      final received = b.chat.conversations.single.last!;
      expect(b.chat.openedFile(received), isNull);
      expect(await b.chat.openBytes(received), photo);
      expect(blossom.requests, isEmpty);

      await a.chat.deleteMessage(a.chat.conversations.single.last!);
      await until(() => b.chat.conversations.isEmpty);
      await until(
        () async => await store.file(Tables.files, received.id) == null,
      );
    });

    test('a file kept in the database by an earlier version opens, and moves '
        'out of it', () async {
      final store = newStore();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      var b = await open(identity: bob, dataKeys: [bobData], store: store);
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      await until(() => b.chat.conversations.isNotEmpty);
      final id = b.chat.conversations.single.last!.id;
      await devices.removeLast().close();
      await store.write(Tables.files, {id: base64.encode(photo)});
      for (final blobs in blossom.blobs.values) {
        blobs.clear();
      }

      b = await open(identity: bob, dataKeys: [bobData], store: store);
      final received = b.chat.conversations.single.last!;
      expect(await b.chat.openBytes(received), photo);
      expect(await store.readAll(Tables.files), isEmpty);
      expect(await (await store.file(Tables.files, id))!.read(), photo);
    });

    test('a launch deletes the files that no message has', () async {
      final store = newStore();
      var a = await open(identity: alice, dataKeys: [aliceData], store: store);
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      final sent = a.chat.conversations.single.last!;
      await devices.removeLast().close();
      final orphan = 'ab' * 32;
      for (final table in [Tables.files, Tables.pendingBlobs]) {
        await store.putFile(table, orphan, await LocalFile.of(other));
      }

      a = await open(identity: alice, dataKeys: [aliceData], store: store);
      for (final table in [Tables.files, Tables.pendingBlobs]) {
        await until(() async => await store.file(table, orphan) == null);
      }
      expect(await (await store.file(Tables.files, sent.id))!.read(), photo);
    });

    test('without servers of its own, a file goes to the one of iolite, by a '
        'key made for it, then to the others when it refuses', () async {
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        fileServer: _serverOfIolite,
      );
      final conversation = a.chat.conversationWith({bob.publicKey});
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      final first = conversation.last!.file!;
      expect(first.url, '$_serverOfIolite/${first.sha256}');
      expect(first.fallbacks, isEmpty);
      expect(
        blossom.uploaders[first.sha256],
        isNot(anyOf(alice.publicKey, aliceData.publicKey)),
      );

      blossom.refusing.add(_serverOfIolite);
      await a.chat.sendBytes({bob.publicKey}, other, mimeType: 'image/png');
      final second = conversation.messages
          .singleWhere((m) => m.file!.sha256 != first.sha256)
          .file!;
      expect(second.url, '$serverOne/${second.sha256}');
      expect(second.fallbacks, ['$serverTwo/${second.sha256}']);
    });

    test('between two people, a file goes to the inbox servers of the '
        'recipient, for them and the other devices of the sender', () async {
      blossom = FakeBlossom([serverOne, serverTwo, _inboxOfBob]);
      await receiveFilesOn(bob, _inboxOfBob);
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);

      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      await a.chat.sendBytes({bob.publicKey}, other, mimeType: 'image/png');
      final file = a.chat.conversations.single.messages.first.file!;
      expect(file.url, '$_inboxOfBob/${file.sha256}');
      expect(blossom.blobs[serverOne], isEmpty);
      expect(blossom.readers[_inboxOfBob]![file.sha256], hasLength(2));
      final anyone = await blossom.client.get(Uri.parse(file.url));
      expect(anyone.statusCode, 404);

      await until(() => b.chat.conversations.firstOrNull?.messages.length == 2);
      final received = b.chat.conversations.single.messages;
      expect(
        {for (final m in received) await b.chat.openBytes(m)},
        {photo, other},
      );
      final asBob = {
        for (final event in blossom.authorizations)
          if (event['pubkey'] == bob.publicKey) event['id']: event,
      };
      expect(asBob, hasLength(1), reason: 'one token reads every file');
      final token = [
        for (final tag in asBob.values.single['tags']! as List)
          (tag as List).first,
      ];
      expect(token, containsAll(['t', 'server', 'expiration']));
      expect(token, isNot(contains('x')));

      final again = await open(identity: alice, dataKeys: [aliceData]);
      await until(
        () => again.chat.conversations.firstOrNull?.messages.length == 2,
      );
      final copies = again.chat.conversations.single.messages;
      expect(
        {for (final m in copies) await again.chat.openBytes(m)},
        {photo, other},
      );
    });

    test('a forwarded file is encrypted and uploaded again, from the device '
        'of the one it was sent to', () async {
      blossom = FakeBlossom([serverOne, serverTwo, _inboxOfBob]);
      await receiveFilesOn(bob, _inboxOfBob);
      final carol = _factory.createWithNewKeyPair();
      (await relayListsOf(relay, carol)).forEach(relay.publish);
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      final c = await open(
        identity: carol,
        dataKeys: [_factory.createWithNewKeyPair()],
      );
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      await until(() => b.chat.conversations.isNotEmpty);
      final received = b.chat.conversations.single.last!;
      expect(received.file!.url, startsWith(_inboxOfBob));

      await b.chat.forward(received, {carol.publicKey});
      final forwarded = b.chat.conversationWith({carol.publicKey}).last!;
      expect(forwarded.file!.sha256, isNot(received.file!.sha256));
      expect(forwarded.file!.key, isNot(received.file!.key));
      expect(forwarded.file!.url, isNot(startsWith(_inboxOfBob)));
      expect(await b.chat.openedBytes(forwarded), photo);

      await until(() => c.chat.conversations.isNotEmpty);
      final theirs = c.chat.conversations.single.last!;
      expect(theirs.sender, bob.publicKey);
      expect(await c.chat.openBytes(theirs), photo);
    });

    test('a file for a group goes by link', () async {
      blossom = FakeBlossom([serverOne, serverTwo, _inboxOfBob]);
      await receiveFilesOn(bob, _inboxOfBob);
      final carol = _factory.createWithNewKeyPair();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.sendBytes(
        {bob.publicKey, carol.publicKey},
        photo,
        mimeType: 'image/png',
      );
      final file = a.chat.conversations.single.last!.file!;
      expect(file.url, '$serverOne/${file.sha256}');
      expect(blossom.blobs[_inboxOfBob], isEmpty);
    });

    test('another device deletes a file with the key made for it', () async {
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        fileServer: _serverOfIolite,
      );
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      expect(blossom.blobs[_serverOfIolite], isNotEmpty);

      final again = await open(identity: alice, dataKeys: [aliceData]);
      await until(() => again.chat.conversations.isNotEmpty);
      await again.chat.deleteMessage(again.chat.conversations.single.last!);
      await until(() => blossom.blobs[_serverOfIolite]!.isEmpty);
    });
  });

  group('files that wait', () {
    final photo = Uint8List.fromList(List.generate(500, (i) => i % 251));

    test('one no server answers for is sent at the next launch', () async {
      final store = newStore();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      blossom.isDown = true;
      await a.chat.sendBytes(
        {bob.publicKey},
        photo,
        mimeType: 'image/png',
        width: 4,
        height: 3,
      );
      final conversation = a.chat.conversations.single;
      expect(conversation.messages, isEmpty);
      final waiting = a.chat.pendingFilesOf(conversation).single;
      expect(waiting.refusal, isNull);
      expect(waiting.file.mimeType, 'image/png');
      expect(wrapsFor(relay, bob.publicKey), isEmpty);
      await devices.removeLast().close();

      blossom.isDown = false;
      final again = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      await until(
        () => again.chat.conversations.firstOrNull?.last?.file != null,
      );
      final sent = again.chat.conversations.single.last!;
      expect(
        again.chat.pendingFilesOf(again.chat.conversations.single),
        isEmpty,
      );
      expect((sent.file!.width, sent.file!.height), (4, 3));
      expect(await again.chat.openBytes(sent), photo);
      expect(await store.readAll(Tables.pendingFiles), isEmpty);
      expect(await store.readAll(Tables.pendingBlobs), isEmpty);
      await until(() => wrapsFor(relay, bob.publicKey).length == 1);
    });

    test('one the user gives up on is not sent', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      blossom.isDown = true;
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      final conversation = a.chat.conversations.single;
      await a.chat.cancelFile(a.chat.pendingFilesOf(conversation).single);
      expect(a.chat.conversations, isEmpty);
      expect(await a.chat.store.pendingFiles(newKey: () => ""), isEmpty);
    });

    test('one every server refuses since says why, until it is tried '
        'again', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      blossom.isDown = true;
      await a.chat.sendBytes({bob.publicKey}, photo, mimeType: 'image/png');
      final conversation = a.chat.conversations.single;
      final waiting = a.chat.pendingFilesOf(conversation).single;

      blossom
        ..isDown = false
        ..refusing.addAll([serverOne, serverTwo]);
      await a.chat.retryFile(waiting);
      expect(
        waiting.refusal,
        isA<ChatFileException>().having(
          (e) => e.details,
          'details',
          contains('not on the list'),
        ),
      );
      expect(a.chat.pendingFilesOf(conversation), [waiting]);

      blossom.refusing.clear();
      await a.chat.retryFile(waiting);
      expect(a.chat.pendingFilesOf(conversation), isEmpty);
      expect(conversation.last!.file, isNotNull);
    });
  });
}
