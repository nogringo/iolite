import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/models.dart';

import 'chat_devices.dart';

const _factory = Bip340SignerFactory();

void main() {
  group('a header on one line', () {
    final id = '1' * 64;
    final conversationId = '2' * 64;
    final sender = '3' * 64;
    final followed = '4' * 64;

    MessageHeader again(MessageHeader header) =>
        MessageHeader.tryDecode(id, header.encode(), shared: {})!;

    test('keeps the time to the millisecond and what it follows', () {
      final header = again(
        MessageHeader(
          id: id,
          conversationId: conversationId,
          sender: sender,
          time: 1700000000123,
          after: followed,
          afterAt: 1700000000045,
          subject: 'the trip in May',
        ),
      );
      expect(header.time, 1700000000123);
      expect(header.after, followed);
      expect(header.afterAt, 1700000000045);
      expect(header.subject, 'the trip in May');

      final alone = again(
        MessageHeader(
          id: id,
          conversationId: conversationId,
          sender: sender,
          time: 1700000000000,
        ),
      );
      expect(alone.time, 1700000000000);
      expect(alone.after, isNull);
      expect(alone.followsNothing, isFalse);
      expect(alone.subject, isNull);

      final first = again(
        MessageHeader(
          id: id,
          conversationId: conversationId,
          sender: sender,
          time: 1700000000000,
          followsNothing: true,
          subject: 'the trip in May',
        ),
      );
      expect(first.after, isNull);
      expect(first.followsNothing, isTrue);
      expect(first.subject, 'the trip in May');

      final untimed = again(
        MessageHeader(
          id: id,
          conversationId: conversationId,
          sender: sender,
          time: 1700000000999,
          after: followed,
        ),
      );
      expect(untimed.after, followed);
      expect(untimed.afterAt, isNull);
    });

    test('written before the order, it reads at its second', () {
      final named = MessageHeader.tryDecode(
        id,
        '$conversationId 1700000000 $sender the trip',
        shared: {},
      )!;
      expect(named.time, 1700000000000);
      expect(named.after, isNull);
      expect(named.subject, 'the trip');

      final plain = MessageHeader.tryDecode(
        id,
        '$conversationId 1700000000 $sender',
        shared: {},
      )!;
      expect(plain.conversationId, conversationId);
      expect(plain.sender, sender);
      expect(plain.subject, isNull);
    });
  });

  group('what the user sent from elsewhere', () {
    useChatDevices();

    int now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

    Future<Nip01Event> send(
      NostrSigner from,
      String content, {
      required int at,
      List<List<String>> tags = const [],
    }) async {
      final rumor = Nip01Event(
        pubkey: from.publicKey,
        kind: kChatMessageKind,
        createdAt: at,
        tags: [
          ['p', from == alice ? bob.publicKey : alice.publicKey],
          ...tags,
        ],
        content: content,
      );
      relay.publish(
        await GiftWrap(
          signer: () => from,
          eventVerifier: Bip340EventVerifier(),
          signerFactory: _factory,
        ).toGiftWrap(rumor: rumor, recipientPubkey: alice.publicKey),
      );
      return rumor;
    }

    test('with another client, reads all that came before', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await send(bob, 'one', at: now() - 60);
      await send(bob, 'two', at: now() - 50);
      await until(() => contentsOf(a).length == 2);
      final conversation = a.chat.conversations.single;
      expect(a.chat.unreadOf(conversation), 2);

      await send(alice, 'an answer', at: now() - 40);
      await until(() => contentsOf(a).length == 3);
      expect(a.chat.unreadOf(conversation), 0);

      await send(bob, 'three', at: now() - 30);
      await until(() => contentsOf(a).length == 4);
      expect(a.chat.unreadOf(conversation), 1);
    });

    test('with iolite, reads up to what it follows', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final one = await send(bob, 'one', at: now() - 60);
      await send(bob, 'two', at: now() - 50);
      await send(
        alice,
        'an answer to one',
        at: now() - 40,
        tags: [
          ['ms', '0'],
          ['after', one.id, '${one.createdAt * 1000}'],
        ],
      );
      await until(() => contentsOf(a).length == 3);
      expect(a.chat.unreadOf(a.chat.conversations.single), 1);
    });

    test('at a time they had scheduled, reads nothing', () async {
      final store = newStore();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      await send(bob, 'one', at: now() - 60);
      await send(
        alice,
        'scheduled',
        at: now() - 40,
        tags: [
          ['ms', '0'],
        ],
      );
      await until(() => contentsOf(a).length == 2);
      expect(a.chat.unreadOf(a.chat.conversations.single), 1);

      devices.remove(a);
      await a.close();
      final reopened = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      await until(() => contentsOf(reopened).length == 2);
      expect(reopened.chat.unreadOf(reopened.chat.conversations.single), 1);
    });
  });

  group('the order of messages', () {
    useChatDevices();

    int now() => DateTime.now().millisecondsSinceEpoch;

    /// What Bob sends from a device whose clock says [at], in milliseconds.
    Nip01Event fromBob(
      String content, {
      required int at,
      List<List<String>> tags = const [],
    }) => Nip01Event(
      pubkey: bob.publicKey,
      kind: kChatMessageKind,
      createdAt: at ~/ 1000,
      tags: [
        ['p', alice.publicKey],
        ['ms', '${at % 1000}'],
        ...tags,
      ],
      content: content,
    );

    Future<void> sendFromBob(Nip01Event rumor) async => relay.publish(
      await GiftWrap(
        signer: () => bob,
        eventVerifier: Bip340EventVerifier(),
        signerFactory: _factory,
      ).toGiftWrap(rumor: rumor, recipientPubkey: alice.publicKey),
    );

    test('a burst within a second keeps the order it was sent in', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      final sent = [for (var i = 0; i < 30; i++) '$i'];
      for (final text in sent) {
        await a.chat.send({bob.publicKey}, text);
      }
      expect(contentsOf(a), sent);
      final times = [
        for (final message in a.chat.conversations.single.messages)
          message.time,
      ];
      for (final (at, time) in times.indexed.skip(1)) {
        expect(time, greaterThan(times[at - 1]));
      }

      await until(() => contentsOf(b).length == sent.length);
      expect(contentsOf(b), sent);
      final later = await open(identity: alice, dataKeys: [aliceData]);
      await until(() => contentsOf(later).length == sent.length);
      expect(contentsOf(later), sent);
    });

    test('an answer from a clock behind goes after what it answers', () async {
      final store = newStore();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'when?');
      final conversation = a.chat.conversations.single;
      final question = conversation.last!;
      a.chat.markRead(conversation);
      await until(() => contentsOf(b).isNotEmpty);

      await sendFromBob(
        fromBob(
          'at noon',
          at: question.time - 120000,
          tags: [
            ['after', question.id, '${question.time}'],
          ],
        ),
      );
      await until(() => contentsOf(a).length == 2);
      expect(contentsOf(a), ['when?', 'at noon']);
      expect(a.chat.unreadOf(conversation), 1);
      a.chat.markRead(conversation);
      expect(a.chat.unreadOf(conversation), 0);

      await a.chat.send({bob.publicKey}, 'see you');
      expect(contentsOf(a), ['when?', 'at noon', 'see you']);
      final last = conversation.last!;
      expect(last.after?.id, named(conversation, 'at noon').id);
      expect(last.after?.at, question.time - 120000);
      await until(() => contentsOf(b).length == 2);
      expect(contentsOf(b), ['when?', 'see you']);

      devices.remove(a);
      await a.close();
      final reopened = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      await until(() => contentsOf(reopened).length == 3);
      expect(contentsOf(reopened), ['when?', 'at noon', 'see you']);
      expect(reopened.chat.unreadOf(reopened.chat.conversations.single), 0);
    });

    test('one that comes before the message it follows moves once that one '
        'comes', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final at = now();
      final first = fromBob('first', at: at);
      await sendFromBob(fromBob('between', at: at - 60000));
      await sendFromBob(
        fromBob(
          'from a clock behind',
          at: at - 120000,
          tags: [
            ['after', first.id],
          ],
        ),
      );
      await until(() => contentsOf(a).length == 2);
      expect(contentsOf(a), ['from a clock behind', 'between']);

      await sendFromBob(first);
      await until(() => contentsOf(a).length == 3);
      expect(contentsOf(a), ['between', 'first', 'from a clock behind']);
    });

    test('the time it gives the message it follows places it while that one '
        'is missing', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final at = now();
      final first = fromBob('first', at: at);
      await sendFromBob(fromBob('between', at: at - 60000));
      await sendFromBob(
        fromBob(
          'from a clock behind',
          at: at - 120000,
          tags: [
            ['after', first.id, '$at'],
          ],
        ),
      );
      await until(() => contentsOf(a).length == 2);
      expect(contentsOf(a), ['between', 'from a clock behind']);

      await sendFromBob(first);
      await until(() => contentsOf(a).length == 3);
      expect(contentsOf(a), ['between', 'first', 'from a clock behind']);
    });

    test('a message of another conversation does not move it', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({alice.publicKey}, 'a note');
      final note = a.chat.conversations.single.last!;
      await sendFromBob(fromBob('between', at: note.time - 60000));
      await sendFromBob(
        fromBob(
          'from a clock behind',
          at: note.time - 120000,
          tags: [
            ['after', note.id, '${note.time}'],
          ],
        ),
      );
      await until(() => a.chat.conversations.length == 2);
      final theirs = a.chat.conversationWith({bob.publicKey});
      await until(() => theirs.messages.length == 2);
      expect(
        [for (final message in theirs.messages) message.content],
        ['from a clock behind', 'between'],
      );
    });

    test('an edit keeps its place, and so do those that follow it', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({bob.publicKey}, 'when?');
      final conversation = a.chat.conversations.single;
      final question = conversation.last!;
      await sendFromBob(
        fromBob(
          'at noon',
          at: question.time - 120000,
          tags: [
            ['after', question.id],
          ],
        ),
      );
      await until(() => contentsOf(a).length == 2);
      expect(contentsOf(a), ['when?', 'at noon']);

      await a.chat.editMessage(question, 'when, then?');
      expect(contentsOf(a), ['when, then?', 'at noon']);
      expect(conversation.messages.first.time, question.time);

      final later = await open(identity: alice, dataKeys: [aliceData]);
      // the kind 5 that says what the edit replaced may come last
      await until(
        () => listEquals(contentsOf(later), ['when, then?', 'at noon']),
      );
    });

    test('once the message it follows is gone, it goes back to its time or '
        'the one it gave', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({bob.publicKey}, 'when?');
      final conversation = a.chat.conversations.single;
      final question = conversation.last!;
      await sendFromBob(fromBob('earlier', at: question.time - 60000));
      await sendFromBob(
        fromBob(
          'untimed',
          at: question.time - 120000,
          tags: [
            ['after', question.id],
          ],
        ),
      );
      await until(() => contentsOf(a).length == 3);
      expect(contentsOf(a), ['earlier', 'when?', 'untimed']);

      await a.chat.deleteMessage(question);
      expect(contentsOf(a), ['untimed', 'earlier']);
    });
  });
}
