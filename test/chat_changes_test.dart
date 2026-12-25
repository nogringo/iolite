import 'dart:async';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/data_keys/data_events.dart';
import 'package:iolite/src/storage/local_store.dart';

import 'chat_devices.dart';
import 'local_files.dart';
import 'moody_signer.dart';

const _factory = Bip340SignerFactory();

/// A relay that does not follow NIP-40.
class _KeepsExpired extends MockRelay {
  @override
  List<Nip01Event> matchingEvents(Filter filter) =>
      events.where(filter.matches).toList();
}

void main() {
  useChatDevices();

  test('a message with a timer expires on every wrap, seal and copy', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    a.chat.setDisappearAfter(conversation.id, 3600);
    expect(a.chat.disappearAfter(conversation.id), 3600);

    await a.chat.send({bob.publicKey}, 'for an hour');
    final sent = conversation.last!;
    expect(sent.expiresAt, sent.createdAt + 3600);
    expect(expirationOf(sent.rumor), isNull);

    await until(
      () =>
          wrapsFor(relay, bob.publicKey).isNotEmpty &&
          dataOf(
            relay,
            aliceData.publicKey,
          ).any((wrap) => expirationOf(wrap) != null),
    );
    final forBob = wrapsFor(relay, bob.publicKey).single;
    expect(expirationOf(forBob), sent.expiresAt);
    final opened = await GiftWrap(
      signer: () => bob,
      eventVerifier: Bip340EventVerifier(),
      signerFactory: _factory,
    ).fromGiftWrap(giftWrap: forBob);
    expect(expirationOf(opened.seal), sent.expiresAt);
    expect(opened.rumor.id, sent.id);

    final b = await open(identity: bob, dataKeys: [bobData]);
    await until(() => b.chat.conversations.isNotEmpty);
    expect(b.chat.conversations.single.last!.expiresAt, sent.expiresAt);

    // the timer and the copy reach the other device of the sender
    final other = await open(identity: alice, dataKeys: [aliceData]);
    await until(
      () =>
          other.chat.disappearAfter(conversation.id) == 3600 &&
          other.chat.conversations.isNotEmpty,
    );
    expect(other.chat.conversations.single.last!.expiresAt, sent.expiresAt);

    a.chat.setDisappearAfter(conversation.id, 0);
    await a.chat.send({bob.publicKey}, 'for good');
    expect(named(conversation, 'for good').expiresAt, isNull);
    await until(() => other.chat.disappearAfter(conversation.id) == 0);
  });

  test('a message leaves both sides once its time is up', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    await a.chat.send({bob.publicKey}, 'stays');
    a.chat.setDisappearAfter(conversation.id, 4);
    await a.chat.send({bob.publicKey}, 'goes');
    await until(
      () =>
          b.chat.conversations.isNotEmpty &&
          b.chat.conversations.single.messages.length == 2,
    );
    final theirs = b.chat.conversations.single;
    expect(b.chat.unreadOf(theirs), 2);

    await until(
      () => conversation.messages.length == 1 && theirs.messages.length == 1,
    );
    expect(conversation.last!.content, 'stays');
    expect(theirs.last!.content, 'stays');
    expect(b.chat.unreadOf(theirs), 1);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(await b.chat.store.messages(), hasLength(1));
    expect(await b.chat.store.expirations(), isEmpty);
  });

  test('a message that expired while the app was closed is gone', () async {
    final store = newStore();
    final a = await open(identity: alice, dataKeys: [aliceData], store: store);
    final conversation = a.chat.conversationWith({bob.publicKey});
    a.chat.setDisappearAfter(conversation.id, 2);
    await a.chat.send({bob.publicKey}, 'short lived');
    expect(await a.chat.store.messages(), hasLength(1));
    await devices.removeLast().close();

    await Future<void>.delayed(const Duration(seconds: 3));
    final again = await open(
      identity: alice,
      dataKeys: [aliceData],
      store: store,
    );
    expect(again.chat.conversations, isEmpty);
    expect(await again.chat.store.messages(), isEmpty);
    expect(await again.chat.store.expirations(), isEmpty);
  });

  test('an expired wrap a relay still serves is ignored', () async {
    final past = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 60;
    final expired =
        await GiftWrap(
          signer: () => bob,
          eventVerifier: Bip340EventVerifier(),
          signerFactory: _factory,
        ).toGiftWrap(
          rumor: Nip01Event(
            pubkey: bob.publicKey,
            kind: kChatMessageKind,
            tags: [
              ['p', alice.publicKey],
            ],
            content: 'too late',
          ),
          recipientPubkey: alice.publicKey,
          additionalTags: [
            ['expiration', '$past'],
          ],
        );
    relay.publish(expired);

    final b = await open(identity: bob, dataKeys: [bobData]);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await b.chat.send({alice.publicKey}, 'on time');
    await until(() => a.chat.conversations.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(a.chat.conversations.single.messages.map((m) => m.content), [
      'on time',
    ]);
  });

  test('a copy that expired is deleted from a relay that still serves it, '
      'once and not before its day is over', () async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    Future<Nip01Event> copy({required int day}) => sealData(
      aliceData,
      kind: kDataRecordKind,
      tags: [
        ['expiration', '$day'],
      ],
      content: {
        'rumor': Nip01Event(
          pubkey: alice.publicKey,
          kind: kChatMessageKind,
          tags: [
            ['p', bob.publicKey],
          ],
          content: 'short lived',
        ).toJson(),
        'expiration': now - 60,
      },
      createdAt: now - 3600,
    );
    final over = await copy(day: now - 10), today = await copy(day: now + 3600);
    final keeper = _KeepsExpired();
    await keeper.start();
    addTearDown(keeper.stop);
    keeper.events.addAll([over, today]);
    List<Nip01Event> deletions() => keeper.matchingEvents(
      Filter(kinds: [kDeletionKind], authors: [aliceData.publicKey]),
    );

    final store = newStore();
    Future<Device> openAlice() => open(
      identity: alice,
      dataKeys: [aliceData],
      store: store,
      dataRelays: [keeper.url],
    );
    final a = await openAlice();
    await until(() => deletions().isNotEmpty);
    expect(deletions().single.getTags('e'), [over.id]);
    expect(a.chat.conversations, isEmpty);
    await devices.removeLast().close();

    // as one that follows no deletion either
    keeper.events.add(over);
    await openAlice();
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(deletions(), hasLength(1));
  });

  test('the name of a group stays when its messages disappear', () async {
    final carol = _factory.createWithNewKeyPair();
    (await relayListsOf(relay, carol)).forEach(relay.publish);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final group = a.chat.conversationWith({bob.publicKey, carol.publicKey});
    a.chat.setDisappearAfter(group.id, 3600);

    await a.chat.setSubject(group, 'Trip');
    await a.chat.send(group.othersThan(alice.publicKey), 'when?');
    expect(a.chat.subjectOf(group), 'Trip');
    expect(
      {for (final m in group.messages) m.content: m.expiresAt != null},
      {'': false, 'when?': true},
    );
  });

  test('a deleted message leaves both sides and the data relays', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    await a.chat.send({bob.publicKey}, 'stays');
    await until(() => dataOf(relay, aliceData.publicKey).length == 1);
    final kept = dataOf(relay, aliceData.publicKey).single.id;
    await a.chat.send({bob.publicKey}, 'oops');
    await until(() => dataOf(relay, aliceData.publicKey).length == 2);
    final copy = dataOf(
      relay,
      aliceData.publicKey,
    ).firstWhere((wrap) => wrap.id != kept).id;
    await until(() => contentsOf(b).length == 2);

    await a.chat.deleteMessage(named(conversation, 'oops'));
    expect(contentsOf(a), ['stays']);
    await until(() => contentsOf(b).length == 1);
    expect(contentsOf(b), ['stays']);
    expect(await a.chat.store.messages(), hasLength(1));
    expect((await a.chat.store.copies()).values.single, {
      aliceData.publicKey: kept,
    });

    // NIP-17: the request is one more wrap to the other
    await until(() => wrapsFor(relay, bob.publicKey).length == 3);
    expect(wrapsFor(relay, alice.publicKey), isEmpty);
    // the data key takes its copy of the message off the relay
    await until(() {
      final ids = dataOf(relay, aliceData.publicKey).map((event) => event.id);
      return ids.length == 2 && !ids.contains(copy);
    });
    final deletions = relay.matchingEvents(
      Filter(kinds: [5], authors: [aliceData.publicKey]),
    );
    expect(deletions.single.tags, contains(equals(['e', copy])));
    await until(() async => (await b.chat.store.messages()).length == 1);
  });

  test('a device that opens later does not show a deleted message', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    await a.chat.send({bob.publicKey}, 'stays');
    await a.chat.send({bob.publicKey}, 'oops');
    await a.chat.deleteMessage(named(conversation, 'oops'));
    await until(
      () =>
          wrapsFor(relay, bob.publicKey).length == 3 &&
          dataOf(relay, aliceData.publicKey).length == 3,
    );

    final b = await open(identity: bob, dataKeys: [bobData]);
    final other = await open(
      identity: _factory.readOnly(alice.publicKey),
      dataKeys: [_factory.create((aliceData as Bip340Signer).privateKey!)],
    );
    await until(() => contentsOf(b).isNotEmpty && contentsOf(other).isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(contentsOf(b), ['stays']);
    expect(contentsOf(other), ['stays']);
  });

  test('a message deleted while the app was closed is gone', () async {
    final store = newStore();
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData], store: store);
    await a.chat.send({bob.publicKey}, 'oops');
    await until(() async => (await b.chat.store.messages()).length == 1);
    await devices.removeLast().close();

    await a.chat.deleteMessage(a.chat.conversations.single.last!);
    await until(() => wrapsFor(relay, bob.publicKey).length == 2);
    final again = await open(identity: bob, dataKeys: [bobData], store: store);
    await until(() => again.chat.conversations.isEmpty);
    await until(() async => (await again.chat.store.messages()).isEmpty);
  });

  test('only its author takes a message back', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    await a.chat.send({bob.publicKey}, 'mine');
    await until(() => contentsOf(b).isNotEmpty);
    final message = b.chat.conversations.single.last!;
    await expectLater(b.chat.deleteMessage(message), throwsArgumentError);

    relay.publish(
      await wrapFrom(
        bob,
        alice.publicKey,
        kind: kDeletionKind,
        tags: [
          ['p', alice.publicKey],
          ['e', message.id],
        ],
      ),
    );
    await b.chat.send({alice.publicKey}, 'after');
    await until(() => contentsOf(a).length == 2);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(contentsOf(a), ['mine', 'after']);
  });

  test('a deletion that comes first holds the message back', () async {
    final rumor = Nip01Event(
      pubkey: bob.publicKey,
      kind: kChatMessageKind,
      tags: [
        ['p', alice.publicKey],
      ],
      content: 'taken back',
    );
    relay.publish(
      await wrapFrom(
        bob,
        alice.publicKey,
        kind: kDeletionKind,
        tags: [
          ['p', alice.publicKey],
          ['e', rumor.id],
        ],
      ),
    );
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await until(() async => (await a.chat.store.deletions()).isNotEmpty);

    final sender = GiftWrap(
      signer: () => bob,
      eventVerifier: Bip340EventVerifier(),
      signerFactory: _factory,
    );
    relay.publish(
      await sender.toGiftWrap(rumor: rumor, recipientPubkey: alice.publicKey),
    );
    final b = await open(identity: bob, dataKeys: [bobData]);
    await b.chat.send({alice.publicKey}, 'after');
    await until(() => contentsOf(a).isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(contentsOf(a), ['after']);
  });

  test('the deletion of a message with a timer expires with it', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    a.chat.setDisappearAfter(conversation.id, 3600);
    await a.chat.send({bob.publicKey}, 'oops');
    final expiresAt = conversation.last!.expiresAt;

    await a.chat.deleteMessage(conversation.last!);
    await until(() => wrapsFor(relay, bob.publicKey).length == 2);
    expect(wrapsFor(relay, bob.publicKey).map(expirationOf), [
      expiresAt,
      expiresAt,
    ]);
  });

  test('an edited message takes the place of the one it replaces', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    await a.chat.send({bob.publicKey}, 'helo');
    final before = conversation.last!;
    await until(() => contentsOf(b).length == 1);
    final theirs = b.chat.conversations.single;
    b.chat.markRead(theirs);
    await until(() => dataOf(relay, aliceData.publicKey).length == 1);
    final copy = dataOf(relay, aliceData.publicKey).single.id;

    expect(a.chat.isEdited(before), isFalse);
    await a.chat.editMessage(before, 'hello');
    final after = conversation.messages.single;
    expect(after.content, 'hello');
    expect(after.createdAt, before.createdAt);
    expect(after.id, isNot(before.id));
    expect(a.chat.isEdited(after), isTrue);
    expect(await a.chat.store.messages(), hasLength(1));

    await until(() => contentsOf(b).join() == 'hello');
    expect(b.chat.unreadOf(theirs), 0);
    await until(() => b.chat.isEdited(theirs.messages.single));
    // one more message and its deletion, to the other and to the data key
    await until(() => wrapsFor(relay, bob.publicKey).length == 3);
    await until(() {
      final ids = dataOf(relay, aliceData.publicKey).map((event) => event.id);
      return ids.length == 2 && !ids.contains(copy);
    });

    final other = await open(
      identity: _factory.readOnly(alice.publicKey),
      dataKeys: [_factory.create((aliceData as Bip340Signer).privateKey!)],
    );
    await until(() => contentsOf(other).isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(contentsOf(other), ['hello']);
    expect(
      other.chat.isEdited(other.chat.conversations.single.messages.single),
      isTrue,
    );

    // and after a new launch, from what the device kept
    final store = newStore();
    final kept = await open(
      identity: alice,
      dataKeys: [aliceData],
      store: store,
    );
    await until(() => contentsOf(kept).isNotEmpty);
    await devices.removeLast().close();
    final again = await open(
      identity: alice,
      dataKeys: [aliceData],
      store: store,
    );
    await again.chat.opened;
    expect(
      again.chat.isEdited(again.chat.conversations.single.messages.single),
      isTrue,
    );
  });

  test('an edited message keeps its name of the group and its timer', () async {
    final carol = _factory.createWithNewKeyPair();
    (await relayListsOf(relay, carol)).forEach(relay.publish);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final others = {bob.publicKey, carol.publicKey};
    final group = a.chat.conversationWith(others);
    a.chat.setDisappearAfter(group.id, 3600);
    await a.chat.send(others, 'wen?', subject: 'Trip');
    final before = group.last!;

    await a.chat.editMessage(before, 'when?');
    final after = group.messages.single;
    expect(after.content, 'when?');
    expect(after.expiresAt, before.expiresAt);
    expect(a.chat.subjectOf(group), 'Trip');
    await until(() => wrapsFor(relay, carol.publicKey).length == 3);
    expect(wrapsFor(relay, carol.publicKey).map(expirationOf).toSet(), {
      before.expiresAt,
    });
  });

  test('an edited message keeps its reactions and the answers to it', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(
      identity: bob,
      dataKeys: [bobData],
      copyWait: Duration.zero,
    );
    final mine = a.chat.conversationWith({bob.publicKey});
    await a.chat.send({bob.publicKey}, 'helo');
    await until(() => contentsOf(b).length == 1);
    final theirs = b.chat.conversations.single;
    await b.chat.toggleReaction(named(theirs, 'helo'), '👍');
    await b.chat.toggleReaction(named(theirs, 'helo'), '❤️');
    await b.chat.send({alice.publicKey}, 'yes', replyTo: named(theirs, 'helo'));
    await until(
      () =>
          contentsOf(a).length == 2 &&
          a.chat.reactionsOf(named(mine, 'helo')).length == 2,
    );

    await a.chat.editMessage(named(mine, 'helo'), 'hello');
    await until(() => contentsOf(b).toSet().containsAll({'hello', 'yes'}));
    await until(() => !contentsOf(b).contains('helo'));
    void expectKept(Device device) {
      final conversation = device.chat.conversations.single;
      final edited = named(conversation, 'hello');
      expect(device.chat.reactionsOf(edited), {
        '👍': {bob.publicKey},
        '❤️': {bob.publicKey},
      });
      expect(device.chat.repliedTo(named(conversation, 'yes'))?.id, edited.id);
    }

    expectKept(a);
    expectKept(b);

    // a new device of Bob, whatever comes first: his answer, his reactions,
    // the new version and the deletion are under his data key
    await until(() => dataOf(relay, bobData.publicKey).length == 5);
    final other = await open(identity: bob, dataKeys: [bobData]);
    await until(
      () =>
          contentsOf(other).length == 2 &&
          other.chat
                  .reactionsOf(named(other.chat.conversations.single, 'hello'))
                  .length ==
              2,
    );
    expectKept(other);

    // what Bob gave before the edit, he takes back from the new version
    await b.chat.toggleReaction(named(theirs, 'hello'), '👍');
    await until(() => a.chat.reactionsOf(named(mine, 'hello')).length == 1);
    expect(b.chat.reactionsOf(named(theirs, 'hello')).keys, ['❤️']);

    // deleting it takes what was given to any version
    await a.chat.deleteMessage(named(mine, 'hello'));
    await until(() => !contentsOf(b).contains('hello'));
    expect(await b.chat.store.reactions(), isEmpty);
    expect(await a.chat.store.reactions(), isEmpty);
  });

  test('an edit keeps the reactions while a device writes it down', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(
      identity: bob,
      dataKeys: [bobData],
      copyWait: Duration.zero,
    );
    final mine = a.chat.conversationWith({bob.publicKey});
    await a.chat.send({bob.publicKey}, 'helo');
    await until(() => contentsOf(b).length == 1);
    final original = wrapsFor(relay, bob.publicKey).single;
    await b.chat.toggleReaction(
      named(b.chat.conversations.single, 'helo'),
      '👍',
    );
    await until(() => a.chat.reactionsOf(named(mine, 'helo')).length == 1);
    await a.chat.editMessage(named(mine, 'helo'), 'hello');
    await until(() => contentsOf(b).join() == 'hello');
    // the reaction, the new version and the deletion
    List<Nip01Event> copies() => [
      for (final event in dataOf(relay, bobData.publicKey))
        if (event.kind == kDataRecordKind) event,
    ];
    await until(() => copies().length == 3);

    // the original comes while a new device writes the deletion down
    relay.events.removeWhere((event) => event.id == original.id);
    final store = _HeldDeletions(newStore(), until: original.id);
    final other = await open(identity: bob, dataKeys: [bobData], store: store);
    await store.writing(Tables.deletions);
    await store.writing(Tables.reactions);
    relay.publish(original);
    await until(() => contentsOf(other).join() == 'hello');
    await Future<void>.delayed(const Duration(seconds: 1));
    final edited = named(other.chat.conversations.single, 'hello');
    expect(other.chat.reactionsOf(edited).keys, ['👍']);
    expect(copies(), hasLength(3));
  });

  test('only a text of the user is edited', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    await a.chat.send({bob.publicKey}, 'mine');
    await until(() => contentsOf(b).isNotEmpty);
    final message = b.chat.conversations.single.last!;
    await expectLater(b.chat.editMessage(message, 'x'), throwsArgumentError);

    await a.chat.editMessage(a.chat.conversations.single.last!, 'mine');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(wrapsFor(relay, bob.publicKey), hasLength(1));
  });

  group('removed for oneself', () {
    List<Nip01Event> deletionsBy(NostrSigner signer) => relay.matchingEvents(
      Filter(kinds: [kDeletionKind], authors: [signer.publicKey]),
    );

    test('a received message leaves the devices and the relays of who removes '
        'it, and nobody is told', () async {
      final store = newStore();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData], store: store);
      final other = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'keep');
      await a.chat.send({bob.publicKey}, 'remove');
      await until(() => contentsOf(b).length == 2);
      await until(() => contentsOf(other).length == 2);
      final wraps = wrapsFor(relay, bob.publicKey);
      expect(wraps, hasLength(2));

      await b.chat.removeMessages([
        named(b.chat.conversations.single, 'remove').id,
      ]);
      expect(contentsOf(b), ['keep']);
      await until(() => contentsOf(other).length == 1);
      expect(contentsOf(other), ['keep']);
      await until(() => wrapsFor(relay, bob.publicKey).length == 1);
      final deletion = deletionsBy(bob).single;
      expect(wraps.map((wrap) => wrap.id), contains(deletion.getFirstTag('e')));
      expect(deletion.getFirstTag('k'), '1059');

      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(contentsOf(a), hasLength(2));
      expect(wrapsFor(relay, alice.publicKey), isEmpty);

      // a relay that kept the wrap changes nothing
      wraps.forEach(relay.events.add);
      await devices.removeAt(1).close();
      final again = await open(
        identity: bob,
        dataKeys: [bobData],
        store: store,
      );
      final late = await open(identity: bob, dataKeys: [bobData]);
      await until(() => contentsOf(late).isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(contentsOf(again), ['keep']);
      expect(contentsOf(late), ['keep']);
    });

    test('a message of the user leaves their devices alone, and the identity '
        'signs for the reactions to it', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final other = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'one');
      await a.chat.send({bob.publicKey}, 'two');
      await until(() => contentsOf(b).length == 2);
      await until(() => contentsOf(other).length == 2);
      final conversation = a.chat.conversations.single;

      await a.chat.removeMessages([named(conversation, 'one').id]);
      expect(contentsOf(a), ['two']);
      await until(() => contentsOf(other).length == 1);
      expect(deletionsBy(alice), isEmpty);

      final theirs = b.chat.conversations.single;
      await b.chat.toggleReaction(named(theirs, 'two'), '\u{1F44D}');
      await until(
        () => a.chat.reactionsOf(named(conversation, 'two')).isNotEmpty,
      );
      await a.chat.removeMessages([named(conversation, 'two').id]);
      await until(() => contentsOf(other).isEmpty);
      await until(() => wrapsFor(relay, alice.publicKey).isEmpty);
      expect(deletionsBy(alice), hasLength(1));

      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(contentsOf(b), hasLength(2));
      expect(wrapsFor(relay, bob.publicKey), hasLength(2));
    });

    test('a conversation leaves with all there is in it, and comes back with '
        'a new message', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      final other = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'theirs');
      await until(() => contentsOf(b).isNotEmpty);
      final conversation = b.chat.conversations.single;
      await b.chat.sendBytes(
        {alice.publicKey},
        Uint8List.fromList(List.generate(100, (i) => i)),
        mimeType: 'application/pdf',
      );
      await b.chat.toggleReaction(conversation.messages.first, '\u{1F44D}');
      b.chat.setDraft(conversation.id, 'a draft');
      await until(() => contentsOf(a).length == 2);
      await until(() => contentsOf(other).length == 2);

      await b.chat.removeConversation(conversation);
      expect(b.chat.conversations, isEmpty);
      expect(b.chat.draft(conversation.id), isEmpty);
      await until(() => other.chat.conversations.isEmpty);
      await until(() => wrapsFor(relay, bob.publicKey).isEmpty);
      // the identity signs once, however many they are
      expect(deletionsBy(bob), hasLength(1));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(contentsOf(a), hasLength(2));
      expect(blossom.blobs[serverOne], isNotEmpty);

      await a.chat.send({bob.publicKey}, 'still there?');
      await until(() => contentsOf(b).isNotEmpty);
      expect(contentsOf(b), ['still there?']);
      expect(b.chat.isRequest(b.chat.conversations.single), isFalse);
    });

    test(
      'notes to oneself leave with their files, which nobody else has',
      () async {
        final a = await open(identity: alice, dataKeys: [aliceData]);
        final other = await open(identity: alice, dataKeys: [aliceData]);
        // the same words in the same second would be the message just removed
        Future<void> sendNotes(String text) async {
          await a.chat.send({alice.publicKey}, text);
          await a.chat.sendBytes(
            {alice.publicKey},
            Uint8List.fromList(List.generate(100, (i) => i)),
            mimeType: 'application/pdf',
          );
          await until(() => contentsOf(other).length == 2);
          expect(blossom.blobs[serverOne], isNotEmpty);
        }

        await sendNotes('a note');
        final notes = a.chat.conversations.single;
        // the two may have the same second, and then either is the last
        await a.chat.deleteMessage(
          notes.messages.singleWhere((message) => message.file != null),
        );
        await until(() => blossom.blobs[serverOne]!.isEmpty);
        await until(() => contentsOf(other).length == 1);

        await a.chat.removeConversation(notes);
        await until(() => other.chat.conversations.isEmpty);

        await sendNotes('another note');
        await a.chat.removeConversation(a.chat.conversations.single);
        await until(() => other.chat.conversations.isEmpty);
        await until(() => blossom.blobs[serverOne]!.isEmpty);
      },
    );

    test('an identity that refuses leaves the message where it is', () async {
      final identity = MoodySigner(bob);
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: identity, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'hello');
      await until(() => contentsOf(b).isNotEmpty);
      identity.refuses = true;
      await expectLater(
        b.chat.removeMessages([b.chat.conversations.single.last!.id]),
        throwsA(isA<SignerRequestRejectedException>()),
      );
      expect(contentsOf(b), ['hello']);
      expect(wrapsFor(relay, bob.publicKey), hasLength(1));
    });
  });
}

/// Writes no deletion down before the gift wrap [until] is opened.
class _HeldDeletions extends ForwardingStore {
  final String until;
  final _opened = Completer<void>();
  final _writes = <String, Completer<void>>{};

  _HeldDeletions(super.store, {required this.until});

  /// Completes once something is being written down in [table].
  Future<void> writing(String table) =>
      _writes.putIfAbsent(table, Completer.new).future;

  @override
  Future<void> write(String table, Map<String, String> records) async {
    final writing = _writes.putIfAbsent(table, Completer.new);
    if (!writing.isCompleted) writing.complete();
    if (table == Tables.deletions) {
      await _opened.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () {},
      );
    }
    await store.write(table, records);
    if (table == Tables.wraps &&
        records.containsKey(until) &&
        !_opened.isCompleted) {
      _opened.complete();
    }
  }
}
