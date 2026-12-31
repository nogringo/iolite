import 'dart:convert';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/chat/search.dart';
import 'package:iolite/src/data_keys/data_events.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';
import 'package:iolite/src/storage/local_store.dart';

import 'chat_devices.dart';
import 'local_files.dart';
import 'moody_signer.dart';

const _factory = Bip340SignerFactory();

class _SpyCache extends MemoryDecryptionCache {
  final saved = <String>[];

  @override
  Future<void> save({
    required String accountPubkey,
    required String key,
    required String plaintext,
  }) {
    saved.add(plaintext);
    return super.save(
      accountPubkey: accountPubkey,
      key: key,
      plaintext: plaintext,
    );
  }
}

void main() {
  useChatDevices();

  test(
    'the copy of a sent message goes to the data key, not the identity',
    () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);

      await a.chat.send({bob.publicKey}, 'hello bob');

      await until(() => b.chat.conversations.isNotEmpty);
      final received = b.chat.conversations.single.last!;
      expect(received.content, 'hello bob');
      expect(received.sender, alice.publicKey);

      await until(() => dataOf(relay, aliceData.publicKey).isNotEmpty);
      expect(wrapsFor(relay, bob.publicKey), hasLength(1));
      expect(dataOf(relay, aliceData.publicKey), hasLength(1));
      expect(wrapsFor(relay, alice.publicKey), isEmpty);
    },
  );

  test('another device reads the sent copy with the data key alone', () async {
    final first = await open(identity: alice, dataKeys: [aliceData]);
    await first.chat.send({bob.publicKey}, 'from my phone');
    await until(() => dataOf(relay, aliceData.publicKey).isNotEmpty);

    // the identity of this device refuses every request
    final second = await open(
      identity: _factory.readOnly(alice.publicKey),
      dataKeys: [_factory.create((aliceData as Bip340Signer).privateKey!)],
    );
    await until(() => second.chat.conversations.isNotEmpty);
    final copy = second.chat.conversations.single.last!;
    expect(copy.content, 'from my phone');
    expect(copy.sender, alice.publicKey);
    expect(copy.id, first.chat.conversations.single.last!.id);
  });

  test('every active key gets a copy', () async {
    final second = _factory.createWithNewKeyPair();
    final a = await open(identity: alice, dataKeys: [aliceData, second]);
    await a.chat.send({bob.publicKey}, 'twice');
    await until(() => dataOf(relay, second.publicKey).isNotEmpty);
    expect(dataOf(relay, aliceData.publicKey), hasLength(1));
    expect(dataOf(relay, second.publicKey), hasLength(1));
  });

  test('a data key makes no gift wrap and gets none', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    a.chat.setDraft(conversation.id, 'a draft');
    await a.chat.send({bob.publicKey}, 'hello');
    await until(() => contentsOf(b).isNotEmpty);
    await a.chat.deleteMessage(named(conversation, 'hello'));
    await until(
      () => relay
          .matchingEvents(Filter(kinds: [5], authors: [aliceData.publicKey]))
          .isNotEmpty,
    );

    final wraps = relay.matchingEvents(
      Filter(kinds: [GiftWrap.kGiftWrapEventKind]),
    );
    expect(wraps, isNotEmpty);
    expect(wraps.expand((wrap) => wrap.pTags).toSet(), {bob.publicKey});
    expect(
      relay
          .matchingEvents(Filter(authors: [aliceData.publicKey]))
          .map((event) => event.kind)
          .toSet(),
      {kDataRecordKind, kDataStateKind, 5},
    );
  });

  test('nothing a data key publishes names the user or who they write '
      'to', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    a.chat.setDisappearAfter(conversation.id, 3600);
    a.chat.setBlocked(_factory.createWithNewKeyPair().publicKey, true);
    await a.chat.send({bob.publicKey}, 'for an hour');
    await until(() => dataOf(relay, aliceData.publicKey).length == 3);

    for (final event in dataOf(relay, aliceData.publicKey)) {
      final visible = event.toJsonString();
      for (final secret in [
        alice.publicKey,
        bob.publicKey,
        conversation.id,
        'iolite',
      ]) {
        expect(visible, isNot(contains(secret)));
      }
    }
    final sent = conversation.last!;
    final copy = relay
        .matchingEvents(
          Filter(kinds: [kDataRecordKind], authors: [aliceData.publicKey]),
        )
        .single;
    expect(copy.createdAt, lessThan(sent.createdAt));
    expect(expirationOf(copy)! % (24 * 60 * 60), 0);
    expect(expirationOf(copy), greaterThanOrEqualTo(sent.expiresAt!));
  });

  test('a gift wrap to a data key is never read', () async {
    final mallory = _factory.createWithNewKeyPair();
    final forged =
        await GiftWrap(
          signer: () => mallory,
          eventVerifier: Bip340EventVerifier(),
          signerFactory: _factory,
        ).toGiftWrap(
          rumor: Nip01Event(
            pubkey: alice.publicKey,
            kind: kChatMessageKind,
            tags: [
              ['p', bob.publicKey],
            ],
            content: 'I never wrote this',
          ),
          recipientPubkey: aliceData.publicKey,
        );
    relay.publish(forged);

    final a = await open(identity: alice, dataKeys: [aliceData]);
    await a.chat.send({bob.publicKey}, 'real');
    await until(() => dataOf(relay, aliceData.publicKey).isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(contentsOf(a), ['real']);
  });

  test('a message whose rumor is not from its seal is dropped', () async {
    final mallory = _factory.createWithNewKeyPair();
    final forged =
        await GiftWrap(
          signer: () => mallory,
          eventVerifier: Bip340EventVerifier(),
          signerFactory: _factory,
        ).toGiftWrap(
          rumor: Nip01Event(
            pubkey: bob.publicKey,
            kind: kChatMessageKind,
            tags: [
              ['p', alice.publicKey],
            ],
            content: 'not from bob',
          ),
          recipientPubkey: alice.publicKey,
        );
    relay.publish(forged);

    final a = await open(identity: alice, dataKeys: [aliceData]);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(a.chat.conversations, isEmpty);
  });

  test('a newer draft takes the place of the older one', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final conversation = a.chat.conversationWith({bob.publicKey});

    a.chat.setDraft(conversation.id, 'first');
    await until(() => dataOf(relay, aliceData.publicKey).length == 1);
    final first = dataOf(relay, aliceData.publicKey).single;

    a.chat.setDraft(conversation.id, 'second');
    await until(() => dataOf(relay, aliceData.publicKey).single.id != first.id);
    expect(dataOf(relay, aliceData.publicKey).single.dTag, first.dTag);

    final other = await open(identity: alice, dataKeys: [aliceData]);
    await until(() => other.chat.draft(conversation.id) == 'second');

    // the other device goes on at the same address
    other.chat.setDraft(conversation.id, 'third');
    await until(() => a.chat.draft(conversation.id) == 'third');
    expect(dataOf(relay, aliceData.publicKey).single.dTag, first.dTag);
  });

  test('the message a draft answers follows the draft to the other '
      'devices', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final other = await open(identity: alice, dataKeys: [aliceData]);
    await a.chat.send({bob.publicKey}, 'helo');
    await until(() => contentsOf(other).isNotEmpty);
    final conversation = a.chat.conversations.single;
    String? answeredOn(Device device) =>
        device.chat.draftReply(conversation.id)?.content;
    expect(answeredOn(a), isNull);

    a.chat.setDraftReply(conversation.id, named(conversation, 'helo'));
    expect(answeredOn(a), 'helo');
    await until(() => answeredOn(other) == 'helo');

    // it is the message as it is now
    await a.chat.editMessage(named(conversation, 'helo'), 'hello');
    await until(() => answeredOn(other) == 'hello');
    expect(answeredOn(a), 'hello');

    await a.chat.deleteMessage(named(conversation, 'hello'));
    await until(() => answeredOn(other) == null);
    expect(answeredOn(a), isNull);

    await a.chat.send({bob.publicKey}, 'again');
    a.chat.setDraftReply(conversation.id, named(conversation, 'again'));
    await until(() => answeredOn(other) == 'again');
    other.chat.setDraftReply(conversation.id, null);
    await until(() => answeredOn(a) == null);
  });

  test(
    'a draft still answers a message too old to be read at launch',
    () async {
      final store = newStore();
      final rumors = [
        for (var at = 0; at < 600; at++)
          Nip01Event(
            pubkey: alice.publicKey,
            kind: kChatMessageKind,
            tags: [
              ['p', bob.publicKey],
            ],
            content: 'message $at',
            createdAt: 1767225600 + at * 60,
          ),
      ];
      await store.write(Tables.messages, {
        for (final rumor in rumors) rumor.id: rumor.toJsonString(),
      });
      final conversationId = conversationIdOf({alice.publicKey, bob.publicKey});
      final before = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      before.chat.setDraftReply(
        conversationId,
        ChatMessage.fromRumor(rumors.first),
      );
      await devices.removeLast().close();

      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      expect(a.chat.conversations.single.messages.length, lessThan(600));
      expect(a.chat.draftReply(conversationId)?.content, 'message 0');
    },
  );

  for (final ahead in [false, true]) {
    test('a state written at two addresses keeps one'
        '${ahead ? ', by devices whose clock is ahead' : ''}', () async {
      final name = draftOf(conversationIdOf({alice.publicKey, bob.publicKey}));
      final now =
          DateTime.now().millisecondsSinceEpoch ~/ 1000 + (ahead ? 60 : -60);
      Future<Nip01Event> draft(String d, String text, int createdAt) =>
          sealData(
            aliceData,
            kind: kDataStateKind,
            tags: [
              ['d', d],
            ],
            content: {'name': name, 'content': text},
            createdAt: createdAt,
          );
      relay.publish(await draft('a', 'older', now));
      relay.publish(await draft('c', 'same time', now + 1));
      relay.publish(await draft('b', 'same time too', now + 1));

      final a = await open(identity: alice, dataKeys: [aliceData]);
      final other = await open(identity: alice, dataKeys: [aliceData]);
      await until(() => dataOf(relay, aliceData.publicKey).length == 1);
      expect(dataOf(relay, aliceData.publicKey).single.dTag, 'b');
      final id = conversationIdOf({alice.publicKey, bob.publicKey});
      for (final device in [a, other]) {
        await until(() => device.chat.draft(id) == 'same time too');
      }
    });
  }

  test('a state ahead of the clock does not have another one deleted ahead of '
      'it too', () async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    Future<void> write(String name, String d, int createdAt) async =>
        relay.publish(
          await sealData(
            aliceData,
            kind: kDataStateKind,
            tags: [
              ['d', d],
            ],
            content: {'name': draftOf(name), 'content': d},
            createdAt: createdAt,
          ),
        );
    await write('one', 'one, older', now + 60);
    await write('one', 'one', now + 61);
    await write('two', 'two, older', now - 60);
    await write('two', 'two', now - 59);

    await open(identity: alice, dataKeys: [aliceData]);
    await until(() => dataOf(relay, aliceData.publicKey).length == 2);
    int deletedAt(String d) => relay
        .matchingEvents(
          Filter(kinds: [kDeletionKind], authors: [aliceData.publicKey]),
        )
        .singleWhere(
          (deletion) => deletion
              .getTags('a')
              .contains(addressOfState(aliceData.publicKey, d)),
        )
        .createdAt;
    expect(deletedAt('one, older'), now + 60);
    expect(deletedAt('two, older'), lessThan(now + 60));
  });

  test('a rotation copies everything under the new key', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final conversation = a.chat.conversationWith({bob.publicKey});
    a.chat.setDraft(conversation.id, 'a draft');
    await a.chat.send({bob.publicKey}, 'hello');
    await until(() => dataOf(relay, aliceData.publicKey).length == 2);

    final second = _factory.createWithNewKeyPair();
    await a.chat.copyTo(second);
    await until(() => dataOf(relay, second.publicKey).length == 2);

    final other = await open(identity: alice, dataKeys: [second]);
    await until(
      () =>
          contentsOf(other).isNotEmpty &&
          other.chat.draft(conversation.id) == 'a draft',
    );
    expect(contentsOf(other), ['hello']);
  });

  test('a read marker reaches the other device', () async {
    final b = await open(identity: bob, dataKeys: [bobData]);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await b.chat.send({alice.publicKey}, 'ping');
    await until(() => a.chat.conversations.isNotEmpty);
    final conversation = a.chat.conversations.single;
    expect(a.chat.unreadOf(conversation), 1);

    a.chat.markRead(conversation);
    expect(a.chat.unreadOf(conversation), 0);

    final other = await open(identity: alice, dataKeys: [aliceData]);
    await until(
      () =>
          other.chat.conversations.isNotEmpty &&
          other.chat.unreadOf(other.chat.conversations.single) == 0,
    );
  });

  group('a read marker only goes forward', () {
    Future<Nip01Event> marker(
      Conversation conversation,
      String at, {
      required String d,
      required int createdAt,
    }) => sealData(
      aliceData,
      kind: kDataStateKind,
      tags: [
        ['d', d],
      ],
      content: {'name': readMarkerOf(conversation.id), 'content': at},
      createdAt: createdAt,
    );

    List<Nip01Event> markers() => [
      for (final event in dataOf(relay, aliceData.publicKey))
        if (event.kind == kDataStateKind) event,
    ];

    Future<void> expectReadOnNewDevice() async {
      final other = await open(identity: alice, dataKeys: [aliceData]);
      await until(() => contentsOf(other).length == 3);
      await until(
        () => other.chat.unreadOf(other.chat.conversations.single) == 0,
      );
    }

    for (final sameAddress in [true, false]) {
      test('when one that covers less is written later, at '
          '${sameAddress ? 'the same address' : 'another one'}', () async {
        final b = await open(identity: bob, dataKeys: [bobData]);
        final a = await open(identity: alice, dataKeys: [aliceData]);
        for (final text in ['one', 'two', 'three']) {
          await b.chat.send({alice.publicKey}, text);
        }
        await until(() => contentsOf(a).length == 3);
        final conversation = a.chat.conversations.single;
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final all = await marker(
          conversation,
          '${conversation.headers.last.order}',
          d: 'first',
          createdAt: now - 60,
        );
        relay.publish(all);
        await a.chat.receive(all);
        expect(a.chat.unreadOf(conversation), 0);

        final later = now - 30;
        final less = await marker(
          conversation,
          '${conversation.headers.first.order}',
          d: sameAddress ? 'first' : 'other',
          createdAt: later,
        );
        relay.publish(less);
        await a.chat.receive(less);
        expect(a.chat.unreadOf(conversation), 0);

        await until(
          () => markers().length == 1 && markers().single.createdAt > later,
        );
        expect(markers().single.dTag, 'first');
        await expectReadOnNewDevice();
      });
    }

    for (final inSeconds in [false, true]) {
      test('when one that covers more was written before, in '
          '${inSeconds ? 'seconds' : 'milliseconds'}', () async {
        final b = await open(identity: bob, dataKeys: [bobData]);
        final a = await open(identity: alice, dataKeys: [aliceData]);
        await b.chat.send({alice.publicKey}, 'one');
        await until(() => contentsOf(a).length == 1);
        final conversation = a.chat.conversations.single;
        a.chat.markRead(conversation);
        await until(() => markers().isNotEmpty);
        final written = markers().single;
        await b.chat.send({alice.publicKey}, 'two');
        await b.chat.send({alice.publicKey}, 'three');
        await until(() => contentsOf(a).length == 3);
        expect(a.chat.unreadOf(conversation), 2);

        final last = conversation.headers.last.order;
        final more = await marker(
          conversation,
          '${inSeconds ? last ~/ 1000 : last}',
          d: 'other',
          createdAt: written.createdAt - 60,
        );
        relay.publish(more);
        await a.chat.receive(more);
        expect(a.chat.unreadOf(conversation), 0);

        await until(
          () =>
              markers().length == 1 &&
              markers().single.createdAt > written.createdAt,
        );
        expect(markers().single.dTag, 'other');
        await expectReadOnNewDevice();
      });
    }
  });

  test('a blocked account is hidden, on the other device too', () async {
    final b = await open(identity: bob, dataKeys: [bobData]);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await b.chat.send({alice.publicKey}, 'ping');
    await until(() => a.chat.conversations.isNotEmpty);
    final conversation = a.chat.conversations.single;

    a.chat.setBlocked(bob.publicKey, true);
    expect(a.chat.conversations, isEmpty);
    expect(a.chat.unreadOf(conversation), 0);

    final other = await open(identity: alice, dataKeys: [aliceData]);
    await until(() => other.chat.isBlocked(bob.publicKey));
    expect(other.chat.conversations, isEmpty);

    // the list is state of the data key: the identity published nothing
    final byIdentity = relay.matchingEvents(Filter(authors: [alice.publicKey]));
    expect(byIdentity.map((event) => event.kind).toSet(), {10002, 10050});

    a.chat.setBlocked(bob.publicKey, false);
    expect(a.chat.conversations.single.id, conversation.id);
    await until(() => other.chat.conversations.isNotEmpty);
  });

  test('the name and the note given to someone follow the user to their other '
      'device, and nobody else learns them', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    expect(a.chat.nameGivenTo(bob.publicKey), isNull);
    expect(a.chat.noteOn(bob.publicKey), '');

    a.chat.describe(bob.publicKey, name: ' Uncle\nBob ', note: 'Owes me\n5 ');
    expect(a.chat.nameGivenTo(bob.publicKey), 'Uncle Bob');
    expect(a.chat.noteOn(bob.publicKey), 'Owes me\n5');
    expect(a.chat.named, [bob.publicKey]);

    final other = await open(identity: alice, dataKeys: [aliceData]);
    await until(() => other.chat.nameGivenTo(bob.publicKey) == 'Uncle Bob');
    expect(other.chat.noteOn(bob.publicKey), 'Owes me\n5');

    final byIdentity = relay.matchingEvents(Filter(authors: [alice.publicKey]));
    expect(byIdentity.map((event) => event.kind).toSet(), {10002, 10050});
    final [state] = dataOf(relay, aliceData.publicKey);
    expect(state.kind, kDataStateKind);
    expect(
      jsonEncode(state.toJson()),
      allOf(isNot(contains(bob.publicKey)), isNot(contains('Uncle'))),
    );

    // each is changed without the other
    other.chat.describe(bob.publicKey, name: '');
    expect(other.chat.nameGivenTo(bob.publicKey), isNull);
    expect(other.chat.named, isEmpty);
    await until(() => a.chat.nameGivenTo(bob.publicKey) == null);
    expect(a.chat.noteOn(bob.publicKey), 'Owes me\n5');
  });

  test('a group keeps the messages of those who are not blocked', () async {
    final carol = _factory.createWithNewKeyPair();
    (await relayListsOf(relay, carol)).forEach(relay.publish);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    final c = await open(
      identity: carol,
      dataKeys: [_factory.createWithNewKeyPair()],
    );
    await b.chat.send({alice.publicKey, carol.publicKey}, 'from bob');
    await c.chat.send({alice.publicKey, bob.publicKey}, 'from carol');
    await until(
      () =>
          a.chat.conversations.isNotEmpty &&
          a.chat.conversations.single.messages.length == 2,
    );
    final group = a.chat.conversations.single;

    a.chat.setBlocked(bob.publicKey, true);
    expect(a.chat.messagesOf(group).map((m) => m.content), ['from carol']);
    expect(a.chat.lastOf(group)!.content, 'from carol');
    expect(a.chat.unreadOf(group), 1);
    expect(a.chat.conversations.single.id, group.id);

    a.chat.setBlocked(carol.publicKey, true);
    expect(a.chat.conversations, isEmpty);
  });

  test('the newest subject names a group, for every member', () async {
    final carol = _factory.createWithNewKeyPair();
    (await relayListsOf(relay, carol)).forEach(relay.publish);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    final group = a.chat.conversationWith({bob.publicKey, carol.publicKey});
    expect(a.chat.subjectOf(group), isNull);

    await a.chat.setSubject(group, '  Trip to\nLisbon ');
    expect(a.chat.subjectOf(group), 'Trip to Lisbon');
    expect(
      group.last!.rumor.tags,
      contains(equals(['subject', 'Trip to Lisbon'])),
    );
    await until(() => b.chat.conversations.isNotEmpty);
    final theirs = b.chat.conversations.single;
    expect(b.chat.subjectOf(theirs), 'Trip to Lisbon');

    // a message without the tag leaves the name
    await b.chat.send(theirs.othersThan(bob.publicKey), 'when?');
    await until(() => group.messages.length == 2);
    expect(a.chat.subjectOf(group), 'Trip to Lisbon');

    await a.chat.setSubject(group, 'Trip to Lisbon');
    expect(group.messages, hasLength(2));

    // a message of this second, or its date could not tell it is the newest
    await Future<void>.delayed(const Duration(seconds: 1));
    await b.chat.setSubject(theirs, 'Lisbon');
    await until(() => a.chat.subjectOf(group) == 'Lisbon');

    a.chat.setBlocked(bob.publicKey, true);
    expect(a.chat.subjectOf(group), 'Trip to Lisbon');
    a.chat.setBlocked(bob.publicKey, false);

    await Future<void>.delayed(const Duration(seconds: 1));
    await a.chat.setSubject(group, '');
    expect(a.chat.subjectOf(group), isNull);
    await until(() => b.chat.subjectOf(theirs) == null);
  });

  test('a search finds conversations by their names and messages by their '
      'text', () async {
    final carol = _factory.createWithNewKeyPair();
    (await relayListsOf(relay, carol)).forEach(relay.publish);
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(identity: bob, dataKeys: [bobData]);
    final direct = a.chat.conversationWith({bob.publicKey});
    final group = a.chat.conversationWith({bob.publicKey, carol.publicKey});
    await a.chat.send({bob.publicKey}, 'Un café demain ?');
    await a.chat.setSubject(group, 'Trip to Lisbon');
    await b.chat.send({alice.publicKey}, 'no coffee for me');
    await until(() => direct.messages.length == 2);

    SearchResults find(String text) => search(
      a.chat,
      SearchQuery(text),
      namesOf: (pubkey) => [if (pubkey == bob.publicKey) 'Bob Élan'],
      notesName: 'My notes',
    );

    expect(find('CAFE').messages.single.content, 'Un café demain ?');
    expect(find('CAFE').conversations, isEmpty);
    expect(find('coffee me').messages.single.sender, bob.publicKey);
    expect(find('elan bob').conversations.toSet(), {direct, group});
    expect(find('lisbon').conversations, [group]);
    // the message that names the group has nothing to read
    expect(find('lisbon').messages, isEmpty);
    final npubs = [
      for (final signer in [bob, carol]) Npub(signer.publicKey).encode(),
    ];
    expect(find(npubs.first).conversations.toSet(), {direct, group});
    expect(find(npubs.first).person, isNull);
    expect(find(npubs.last).conversations, [group]);
    expect(find(npubs.last).person, carol.publicKey);
    final stranger = 'ca' * 32;
    expect(find(Npub(stranger).encode()).conversations, isEmpty);
    expect(find(Npub(stranger).encode()).person, stranger);
    expect(find('o').messages.map((message) => message.content), [
      'no coffee for me',
    ]);
    expect(find(' ').isEmpty, isTrue);

    await a.chat.send({alice.publicKey}, 'buy bread');
    final notes = a.chat.conversationWith({alice.publicKey});
    expect(find('notes').conversations, [notes]);

    a.chat.setBlocked(bob.publicKey, true);
    expect(find('coffee').isEmpty, isTrue);
    expect(find('cafe').isEmpty, isTrue);
    expect(find('bob').conversations, [group]);
  });

  test('a subject does not name a conversation between two', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await a.chat.send({bob.publicKey}, 'hello', subject: 'Your bank');
    final conversation = a.chat.conversations.single;
    expect(conversation.last!.subject, 'Your bank');
    expect(a.chat.subjectOf(conversation), isNull);
  });

  group('replies', () {
    // an answer that cites has the address of what it quotes in its content
    ChatMessage saying(Device device, Conversation conversation, String text) =>
        conversation.messages.singleWhere((m) => device.chat.textOf(m) == text);

    test('a reply names the message it answers, for the other too', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'when?');
      await until(() => contentsOf(b).isNotEmpty);
      final theirs = b.chat.conversations.single;
      final question = theirs.last!;
      expect(question.replyTo, isNull);
      expect(b.chat.repliedTo(question), isNull);

      await b.chat.send({alice.publicKey}, 'at noon', replyTo: question);
      final answer = saying(b, theirs, 'at noon');
      // NIP-17: an `e` tag names the message a kind 14 answers, and the
      // content is the text alone, or a client that reads both quotes twice
      expect(answer.rumor.tags, [
        ['p', alice.publicKey],
        ['e', question.id, '', 'reply'],
        ['ms', '${answer.time % 1000}'],
        ['after', question.id, '${question.time}'],
      ]);
      expect(answer.content, 'at noon');
      expect(b.chat.repliedTo(answer), same(question));

      await until(() => contentsOf(a).length == 2);
      final mine = a.chat.conversations.single;
      expect(
        a.chat.repliedTo(saying(a, mine, 'at noon')),
        same(named(mine, 'when?')),
      );
      // a reply costs what a message costs
      expect(wrapsFor(relay, alice.publicKey), hasLength(1));

      final later = await open(identity: bob, dataKeys: [bobData]);
      await until(() => contentsOf(later).length == 2);
      final again = later.chat.conversations.single;
      expect(
        later.chat.repliedTo(saying(later, again, 'at noon'))?.content,
        'when?',
      );
    });

    test('a file answers a message as a text does', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'a photo?');
      await until(() => contentsOf(b).isNotEmpty);
      final theirs = b.chat.conversations.single;
      final question = theirs.last!;

      await b.chat.sendBytes(
        {alice.publicKey},
        Uint8List.fromList(List.generate(500, (i) => i % 251)),
        mimeType: 'image/png',
        replyTo: question,
      );
      final answer = theirs.messages.singleWhere((m) => m.file != null);
      expect(answer.rumor.tags.take(2), [
        ['p', alice.publicKey],
        ['e', question.id, '', 'reply'],
      ]);

      await until(() => contentsOf(a).length == 2);
      final mine = a.chat.conversations.single;
      final received = mine.messages.singleWhere((m) => m.file != null);
      expect(a.chat.repliedTo(received)?.content, 'a photo?');
    });

    test('an edited reply still answers its message', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final conversation = a.chat.conversationWith({bob.publicKey});
      await a.chat.send({bob.publicKey}, 'first');
      final first = conversation.last!;
      await a.chat.send({bob.publicKey}, 'secnd', replyTo: first);

      final before = saying(a, conversation, 'secnd');
      await a.chat.editMessage(before, 'second');
      final after = saying(a, conversation, 'second');
      expect(a.chat.repliedTo(after), same(first));
      expect(after.content, 'second');
      expect(after.rumor.tags, before.rumor.tags);

      // the same text asks nothing of the identity
      await a.chat.editMessage(after, 'second');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(wrapsFor(relay, bob.publicKey), hasLength(4));
    });

    test('a reply outlives the message it answers', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'oops');
      await until(() => contentsOf(b).isNotEmpty);
      final theirs = b.chat.conversations.single;
      await b.chat.send({alice.publicKey}, 'what?', replyTo: theirs.last!);
      await until(() => contentsOf(a).length == 2);
      final mine = a.chat.conversations.single;

      await a.chat.deleteMessage(named(mine, 'oops'));
      await until(() => contentsOf(b).length == 1);
      for (final device in [a, b]) {
        final answer = device.chat.conversations.single.messages.single;
        expect(device.chat.textOf(answer), 'what?');
        expect(answer.replyTo, isNotNull);
        expect(device.chat.repliedTo(answer), isNull);
      }
    });

    test('a message of another conversation or of a blocked account is not '
        'quoted', () async {
      final carol = _factory.createWithNewKeyPair();
      (await relayListsOf(relay, carol)).forEach(relay.publish);
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({bob.publicKey}, 'between us');
      final secret = a.chat.conversations.single.last!;
      await expectLater(
        a.chat.send({carol.publicKey}, 'x', replyTo: secret),
        throwsArgumentError,
      );
      await expectLater(
        a.chat.sendBytes(
          {carol.publicKey},
          Uint8List(8),
          mimeType: 'image/png',
          replyTo: secret,
        ),
        throwsArgumentError,
      );
      expect(contentsOf(a), ['between us']);

      // anyone can name an id
      relay.publish(
        await wrapFrom(
          carol,
          alice.publicKey,
          kind: kChatMessageKind,
          tags: [
            ['p', alice.publicKey],
            ['e', secret.id],
          ],
          content: 'I know',
        ),
      );
      await until(() => contentsOf(a).length == 2);
      final theirs = a.chat.conversationWith({carol.publicKey});
      expect(theirs.last!.replyTo, secret.id);
      expect(a.chat.repliedTo(theirs.last!), isNull);

      await a.chat.send({carol.publicKey}, 'so?', replyTo: theirs.last!);
      final answer = saying(a, theirs, 'so?');
      expect(a.chat.repliedTo(answer)?.content, 'I know');
      a.chat.setBlocked(carol.publicKey, true);
      expect(a.chat.repliedTo(answer), isNull);
    });

    test('a message that cites another one of its conversation quotes '
        'it', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({bob.publicKey}, 'when?');
      final conversation = a.chat.conversations.single;
      final question = conversation.last!;
      Future<ChatMessage> fromBob(String content, [List<String>? tag]) async {
        relay.publish(
          await wrapFrom(
            bob,
            alice.publicKey,
            kind: kChatMessageKind,
            tags: [
              ['p', alice.publicKey],
              ?tag,
            ],
            content: content,
          ),
        );
        await until(
          () => conversation.messages.any((m) => m.content == content),
        );
        return named(conversation, content);
      }

      // NIP-21, as a client that quotes writes it in the text
      final address = Nevent(
        eventId: question.id,
        relays: const ['wss://relay.test'],
        author: alice.publicKey,
        kind: kChatMessageKind,
      ).uri;
      final answer = await fromBob('$address\n\nat noon');
      expect(answer.replyTo, isNull);
      expect(a.chat.repliedTo(answer), same(question));
      expect(a.chat.textOf(answer), 'at noon');
      expect(answer.content, startsWith('nostr:nevent1'));

      final tagged = await fromBob('or later', ['q', question.id, '', '']);
      expect(a.chat.repliedTo(tagged), same(question));
      expect(a.chat.textOf(tagged), 'or later');

      // what is not a message of the conversation stays an address
      final note = Note('f' * 64).uri;
      final shared = await fromBob('read $note');
      expect(a.chat.repliedTo(shared), isNull);
      expect(a.chat.textOf(shared), 'read $note');
      final both = await fromBob('${Note(question.id).uri} like $note');
      expect(a.chat.repliedTo(both), same(question));
      expect(a.chat.textOf(both), 'like $note');

      // an edit keeps the address the user does not see, here on a message
      // the user sent from a client that cites
      relay.publish(
        await wrapFrom(
          alice,
          alice.publicKey,
          kind: kChatMessageKind,
          tags: [
            ['p', bob.publicKey],
          ],
          content: '${Note(answer.id).uri}\n\nto late',
        ),
      );
      await until(() => conversation.messages.length == 6);
      final mine = saying(a, conversation, 'to late');
      await a.chat.editMessage(mine, 'too late');
      final edited = saying(a, conversation, 'too late');
      expect(edited.content, '${Note(answer.id).uri}\n\ntoo late');
      expect(a.chat.repliedTo(edited), same(answer));
    });

    test('the tag marked as the reply is the one a message answers', () {
      final ids = [for (final char in 'abc'.split('')) char * 64];
      String? replyToOf(List<List<String>> tags) => ChatMessage.fromRumor(
        Nip01Event(
          pubkey: alice.publicKey,
          kind: kChatMessageKind,
          tags: [
            ['p', bob.publicKey],
            ...tags,
          ],
          content: '',
        ),
      ).replyTo;

      expect(replyToOf([]), isNull);
      // NIP-17, on a kind 14 and on a kind 15
      expect(
        replyToOf([
          ['e', ids[0], 'wss://relay.test'],
        ]),
        ids[0],
      );
      expect(
        replyToOf([
          ['e', ids[0], '', 'reply'],
        ]),
        ids[0],
      );
      // NIP-10: the root, then the parent, marked or by their place
      expect(
        replyToOf([
          ['e', ids[0], '', 'root'],
          ['e', ids[1], '', 'reply'],
          ['e', ids[2], '', 'mention'],
        ]),
        ids[1],
      );
      expect(
        replyToOf([
          ['e', ids[1], '', 'reply'],
          ['e', ids[0], '', 'root'],
        ]),
        ids[1],
      );
      expect(
        replyToOf([
          ['e', ids[0]],
          ['e', ids[1]],
        ]),
        ids[1],
      );
      expect(
        replyToOf([
          ['e', ids[0], '', 'root'],
        ]),
        ids[0],
      );
      expect(
        replyToOf([
          ['e', ids[2], '', 'mention'],
          ['q', ids[1]],
        ]),
        isNull,
      );
    });
  });

  group('reactions', () {
    Map<String, Set<String>> reactionsOf(Device device) {
      final conversation = device.chat.conversations.singleOrNull;
      final message = conversation?.last;
      return message == null ? const {} : device.chat.reactionsOf(message);
    }

    test('a reaction reaches the other, and the copy the data key', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'hello');
      await until(() => contentsOf(b).isNotEmpty);
      final message = b.chat.conversations.single.last!;

      await b.chat.toggleReaction(message, '👍');
      expect(reactionsOf(b), {
        '👍': {bob.publicKey},
      });
      await until(() => reactionsOf(a).isNotEmpty);
      expect(reactionsOf(a), {
        '👍': {bob.publicKey},
      });
      expect(a.chat.unreadOf(a.chat.conversations.single), 0);

      // NIP-25: a kind 7 that names the message and its author
      final rumor = (await b.chat.store.reactions()).single;
      expect(rumor.kind, kReactionKind);
      expect(rumor.pubkey, bob.publicKey);
      expect(rumor.tags, [
        ['p', alice.publicKey],
        ['e', message.id, '', alice.publicKey],
        ['k', '$kChatMessageKind'],
        ['ms', '${timeOf(rumor) % 1000}'],
      ]);
      await until(() => dataOf(relay, bobData.publicKey).isNotEmpty);
      expect(wrapsFor(relay, alice.publicKey), hasLength(1));
      expect(dataOf(relay, bobData.publicKey), hasLength(1));
      expect(wrapsFor(relay, bob.publicKey), hasLength(1));

      final later = await open(identity: bob, dataKeys: [bobData]);
      await until(() => reactionsOf(later).isNotEmpty);
      expect(reactionsOf(later), {
        '👍': {bob.publicKey},
      });
    });

    test(
      'a reaction taken back leaves both sides and the data relays',
      () async {
        final store = newStore();
        final a = await open(identity: alice, dataKeys: [aliceData]);
        final b = await open(identity: bob, dataKeys: [bobData], store: store);
        await a.chat.send({bob.publicKey}, 'hello');
        await until(() => contentsOf(b).isNotEmpty);
        final message = b.chat.conversations.single.last!;
        await b.chat.toggleReaction(message, '❤️');
        await b.chat.toggleReaction(message, '👍');
        await until(() => reactionsOf(a).length == 2);
        await until(() => dataOf(relay, bobData.publicKey).length == 2);
        final heart = (await b.chat.store.reactions()).singleWhere(
          (rumor) => rumor.content == '❤️',
        );
        final copy = (await b.chat.store
            .copies())[heart.id]![bobData.publicKey];

        await b.chat.toggleReaction(message, '❤️');
        expect(reactionsOf(b).keys, ['👍']);
        await until(() => reactionsOf(a).length == 1);
        expect(reactionsOf(a).keys, ['👍']);
        expect(contentsOf(a), ['hello']);
        expect(await b.chat.store.reactions(), hasLength(1));
        expect((await b.chat.store.copies()).keys, isNot(contains(heart.id)));
        await until(() async => (await a.chat.store.reactions()).length == 1);
        // the data key takes its copy of the reaction off the relay
        await until(() {
          final ids = dataOf(relay, bobData.publicKey).map((event) => event.id);
          return ids.length == 2 && !ids.contains(copy);
        });

        await devices.removeLast().close();
        final again = await open(
          identity: bob,
          dataKeys: [bobData],
          store: store,
        );
        expect(reactionsOf(again).keys, ['👍']);
      },
    );

    test('a reaction that comes before its message waits for it', () async {
      final rumor = Nip01Event(
        pubkey: bob.publicKey,
        kind: kChatMessageKind,
        tags: [
          ['p', alice.publicKey],
        ],
        content: 'late',
      );
      relay.publish(
        await wrapFrom(
          bob,
          alice.publicKey,
          kind: kReactionKind,
          tags: [
            ['e', rumor.id],
          ],
          content: '🙏',
        ),
      );
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await until(() async => (await a.chat.store.reactions()).isNotEmpty);
      expect(a.chat.conversations, isEmpty);

      final sender = GiftWrap(
        signer: () => bob,
        eventVerifier: Bip340EventVerifier(),
        signerFactory: _factory,
      );
      relay.publish(
        await sender.toGiftWrap(rumor: rumor, recipientPubkey: alice.publicKey),
      );
      await until(() => a.chat.conversations.isNotEmpty);
      expect(reactionsOf(a), {
        '🙏': {bob.publicKey},
      });
    });

    test('only a member who is not blocked reacts, once per emoji', () async {
      final mallory = _factory.createWithNewKeyPair();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({bob.publicKey}, 'hello');
      final message = a.chat.conversations.single.last!;
      final named = [
        ['e', message.id],
      ];
      for (final (sender, content) in [
        (mallory, '👎'),
        // NIP-25: a like
        (bob, '+'),
        (bob, '👍'),
      ]) {
        relay.publish(
          await wrapFrom(
            sender,
            alice.publicKey,
            kind: kReactionKind,
            tags: named,
            content: content,
          ),
        );
      }
      await until(() async => (await a.chat.store.reactions()).length == 3);
      expect(reactionsOf(a), {
        '👍': {bob.publicKey},
      });

      await a.chat.toggleReaction(message, '👍');
      expect(reactionsOf(a), {
        '👍': {bob.publicKey, alice.publicKey},
      });
      // the author of the message is the last p, here the user
      expect(
        (await a.chat.store.reactions())
            .singleWhere((rumor) => rumor.pubkey == alice.publicKey)
            .tags
            .where((tag) => tag[0] == 'p'),
        [
          ['p', bob.publicKey],
          ['p', alice.publicKey],
        ],
      );
      a.chat.setBlocked(bob.publicKey, true);
      expect(a.chat.reactionsOf(message), {
        '👍': {alice.publicKey},
      });
    });

    test('a custom emoji keeps the image it came with', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({bob.publicKey}, 'hello');
      final message = a.chat.conversations.single.last!;
      const image = 'https://example.com/soapbox.png';
      for (final (content, url) in [
        (':soapbox:', image),
        // NIP-30 asks for https, and so does a web page
        (':plain:', 'http://example.com/plain.png'),
      ]) {
        relay.publish(
          await wrapFrom(
            bob,
            alice.publicKey,
            kind: kReactionKind,
            tags: [
              ['e', message.id],
              ['emoji', content.substring(1, content.length - 1), url],
            ],
            content: content,
          ),
        );
      }
      await until(() async => (await a.chat.store.reactions()).length == 2);
      expect(a.chat.imageOf(message, ':soapbox:'), Uri.parse(image));
      expect(a.chat.imageOf(message, ':plain:'), isNull);

      await a.chat.toggleReaction(message, ':soapbox:');
      final mine = (await a.chat.store.reactions()).singleWhere(
        (rumor) => rumor.pubkey == alice.publicKey,
      );
      expect(mine.content, ':soapbox:');
      expect(mine.tags, contains(equals(['emoji', 'soapbox', image])));
    });

    test('the reactions to a deleted message leave with it', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'oops');
      await until(() => contentsOf(b).isNotEmpty);
      await b.chat.toggleReaction(b.chat.conversations.single.last!, '😂');
      await until(() => reactionsOf(a).isNotEmpty);
      await until(() => dataOf(relay, bobData.publicKey).length == 1);

      await a.chat.deleteMessage(a.chat.conversations.single.last!);
      expect(await a.chat.store.reactions(), isEmpty);
      await until(() async => (await b.chat.store.reactions()).isEmpty);
      expect(await b.chat.store.copies(), isEmpty);
      await until(() => dataOf(relay, bobData.publicKey).isEmpty);
    });

    test('a reaction to a message with a timer expires with it', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      final conversation = a.chat.conversationWith({bob.publicKey});
      a.chat.setDisappearAfter(conversation.id, 3600);
      await a.chat.send({bob.publicKey}, 'for an hour');
      final expiresAt = conversation.last!.expiresAt;
      await until(() => contentsOf(b).isNotEmpty);

      await b.chat.toggleReaction(b.chat.conversations.single.last!, '👍');
      await until(
        () =>
            wrapsFor(relay, alice.publicKey).isNotEmpty &&
            dataOf(relay, bobData.publicKey).isNotEmpty,
      );
      expect(expirationOf(wrapsFor(relay, alice.publicKey).single), expiresAt);
      expect(
        expirationOf(dataOf(relay, bobData.publicKey).single),
        greaterThanOrEqualTo(expiresAt!),
      );
      expect(expirationOf((await b.chat.store.reactions()).single), isNull);
    });
  });

  test('a report is a kind 1984 signed by the identity', () async {
    final a = await open(identity: alice, dataKeys: [aliceData]);
    await a.chat.report(bob.publicKey, ReportType.spam, details: 'ads');

    List<Nip01Event> reports() => relay.matchingEvents(
      Filter(kinds: [kReportKind], authors: [alice.publicKey]),
    );
    await until(() => reports().isNotEmpty);
    expect(reports().single.tags, [
      ['p', bob.publicKey, 'spam'],
    ]);
    expect(reports().single.content, 'ads');
  });

  group('copies of what the identity opened', () {
    void forgetMessages() =>
        relay.events.removeWhere((e) => e.kind == GiftWrap.kGiftWrapEventKind);

    List<Nip01Event> copiesOf(String dataPubkey) => [
      for (final event in dataOf(relay, dataPubkey))
        if (event.kind == kDataRecordKind) event,
    ];

    test('a new device reads them once the message relays forgot', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(
        identity: bob,
        dataKeys: [bobData],
        copyWait: Duration.zero,
      );
      await a.chat.send({bob.publicKey}, 'hello bob');
      await until(() => b.chat.conversations.isNotEmpty);
      final received = b.chat.conversations.single.last!;
      await b.chat.toggleReaction(received, '👍');
      await a.chat.toggleReaction(a.chat.conversations.single.last!, '🎉');
      await until(() => copiesOf(bobData.publicKey).length == 3);
      expect(wrapsFor(relay, bob.publicKey), isNotEmpty);

      forgetMessages();
      final later = await open(identity: bob, dataKeys: [bobData]);
      await until(() => later.chat.conversations.isNotEmpty);
      final copy = later.chat.conversations.single.last!;
      expect(copy.content, 'hello bob');
      expect(copy.sender, alice.publicKey);
      await until(() => later.chat.reactionsOf(copy).length == 2);
    });

    test('two devices that copy one message at once leave one copy', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final one = await open(
        identity: bob,
        dataKeys: [bobData],
        copyWait: Duration.zero,
      );
      final two = await open(
        identity: bob,
        dataKeys: [bobData],
        copyWait: Duration.zero,
      );
      await a.chat.send({bob.publicKey}, 'twice opened');
      await until(
        () =>
            one.chat.conversations.isNotEmpty &&
            two.chat.conversations.isNotEmpty,
      );
      await until(() => copiesOf(bobData.publicKey).isNotEmpty);
      // the second, if any, leaves with the next deletions
      await Future<void>.delayed(const Duration(seconds: 1));
      await until(() => copiesOf(bobData.publicKey).length == 1);
    });

    test('a message its sender takes back leaves them', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(
        identity: bob,
        dataKeys: [bobData],
        copyWait: Duration.zero,
      );
      await a.chat.send({bob.publicKey}, 'oops');
      await until(() => copiesOf(bobData.publicKey).length == 1);
      final copy = copiesOf(bobData.publicKey).single;

      await a.chat.deleteMessage(a.chat.conversations.single.last!);
      await until(() => b.chat.conversations.isEmpty);
      // the copy of the deletion takes its place
      await until(() {
        final copies = copiesOf(bobData.publicKey);
        return copies.length == 1 && !copies.contains(copy);
      });

      forgetMessages();
      final later = await open(identity: bob, dataKeys: [bobData]);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(later.chat.conversations, isEmpty);
    });

    test('a message removed for oneself leaves them', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(
        identity: bob,
        dataKeys: [bobData],
        copyWait: Duration.zero,
      );
      await a.chat.send({bob.publicKey}, 'not for long');
      await until(() => copiesOf(bobData.publicKey).length == 1);
      final copy = copiesOf(bobData.publicKey).single;

      await b.chat.removeConversation(b.chat.conversations.single);
      await until(() => !copiesOf(bobData.publicKey).contains(copy));

      forgetMessages();
      final later = await open(identity: bob, dataKeys: [bobData]);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(later.chat.conversations, isEmpty);
    });
  });

  test(
    'a message the signer did not open is opened at the next launch',
    () async {
      final store = newStore();
      final identity = MoodySigner(bob)..refuses = true;
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(
        identity: identity,
        dataKeys: [bobData],
        store: store,
      );
      await a.chat.send({bob.publicKey}, 'hello');
      await until(() async => (await b.chat.store.unopened()).isNotEmpty);
      expect(contentsOf(b), isEmpty);
      await devices.removeLast().close();

      // the relay is not asked for it again
      relay.events.removeWhere(
        (event) => event.kind == GiftWrap.kGiftWrapEventKind,
      );
      identity.refuses = false;
      final again = await open(
        identity: identity,
        dataKeys: [bobData],
        store: store,
      );
      await until(() => contentsOf(again).isNotEmpty);
      await until(() async => (await again.chat.store.unopened()).isEmpty);
    },
  );

  test('what is opened stays out of the cache of the signers', () async {
    final cache = _SpyCache();
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final b = await open(
      identity: CachedNostrSigner(bob, cache: cache),
      dataKeys: [bobData],
    );
    await a.chat.send({bob.publicKey}, 'hello');
    await until(() => contentsOf(b).isNotEmpty);
    expect(cache.saved, isEmpty);
  });

  group('requests', () {
    test('a stranger is one until the user answers', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'hello');
      await until(() => contentsOf(b).isNotEmpty);
      final conversation = b.chat.conversations.single;
      expect(b.chat.isRequest(conversation), isTrue);
      expect(a.chat.isRequest(a.chat.conversations.single), isFalse);

      await b.chat.send({alice.publicKey}, 'hi');
      expect(b.chat.isRequest(conversation), isFalse);
    });

    test('accepting one tells the other devices, and nobody else', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      final other = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'hello');
      await until(() => contentsOf(b).isNotEmpty);
      await until(() => contentsOf(other).isNotEmpty);
      expect(other.chat.isRequest(other.chat.conversations.single), isTrue);

      b.chat.accept(b.chat.conversations.single);
      expect(b.chat.isRequest(b.chat.conversations.single), isFalse);
      await until(() => !other.chat.isRequest(other.chat.conversations.single));
      expect(wrapsFor(relay, alice.publicKey), isEmpty);
    });

    test('who the user follows or talks to is no stranger', () async {
      final carol = _factory.createWithNewKeyPair();
      final dave = _factory.createWithNewKeyPair();
      for (final someone in [carol, dave]) {
        for (final list in await relayListsOf(relay, someone)) {
          relay.publish(list);
        }
      }
      relay.publish(
        await bob.sign(
          Nip01Event(
            pubkey: bob.publicKey,
            kind: kFollowListKind,
            tags: [
              ['p', carol.publicKey],
            ],
            content: '',
          ),
        ),
      );
      final store = newStore();
      final b = await open(identity: bob, dataKeys: [bobData], store: store);
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final c = await open(
        identity: carol,
        dataKeys: [_factory.createWithNewKeyPair()],
      );
      final d = await open(
        identity: dave,
        dataKeys: [_factory.createWithNewKeyPair()],
      );
      await b.chat.send({alice.publicKey}, 'hello alice');
      await c.chat.send({bob.publicKey}, 'hello from carol');
      await d.chat.send({bob.publicKey}, 'hello from dave');
      await a.chat.send({bob.publicKey, dave.publicKey}, 'a group');
      await until(() => contentsOf(b).length == 4);
      await until(() async => (await b.chat.store.follows()).isNotEmpty);
      List<String> requestsOf(Device device) => [
        for (final conversation in device.chat.conversations)
          if (device.chat.isRequest(conversation)) conversation.last!.content,
      ];
      expect(requestsOf(b), ['hello from dave']);

      // at the next launch, before any relay answers
      await devices.removeAt(0).close();
      relay.answerRequests = false;
      final again = await open(
        identity: bob,
        dataKeys: [bobData],
        store: store,
      );
      expect(requestsOf(again), ['hello from dave']);
      relay.answerRequests = true;
    });

    test('all of them go at once, for one signature of the identity', () async {
      final senders = [
        alice,
        _factory.createWithNewKeyPair(),
        _factory.createWithNewKeyPair(),
      ];
      final b = await open(identity: bob, dataKeys: [bobData]);
      final other = await open(identity: bob, dataKeys: [bobData]);
      for (final sender in senders) {
        for (final list in await relayListsOf(relay, sender)) {
          relay.publish(list);
        }
        final device = await open(
          identity: sender,
          dataKeys: [_factory.createWithNewKeyPair()],
        );
        await device.chat.send({bob.publicKey}, 'hello');
      }
      await until(() => contentsOf(b).length == 3);
      await until(() => contentsOf(other).length == 3);
      b.chat.accept(b.chat.conversationWith({alice.publicKey}));
      await b.chat.removeConversations(
        b.chat.conversations.where(b.chat.isRequest).toList(),
      );
      expect(b.chat.conversations.single.othersThan(bob.publicKey), [
        alice.publicKey,
      ]);
      await until(() => other.chat.conversations.length == 1);
      await until(() => wrapsFor(relay, bob.publicKey).length == 1);
      expect(
        relay.events.where(
          (event) => event.kind == 5 && event.pubkey == bob.publicKey,
        ),
        hasLength(1),
      );
    });

    test('a conversation stays accepted once the messages of the user '
        'disappeared', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await a.chat.send({bob.publicKey}, 'hello');
      await until(() => contentsOf(b).isNotEmpty);
      final conversation = b.chat.conversations.single;
      b.chat.setDisappearAfter(conversation.id, 2);
      await b.chat.send({alice.publicKey}, 'for a second');
      await until(() => contentsOf(b).length == 1);
      expect(contentsOf(b), ['hello']);
      expect(b.chat.isRequest(conversation), isFalse);
    });
  });

  group('a long history', () {
    const day = 24 * 60 * 60;
    final start = DateTime.utc(2026).millisecondsSinceEpoch ~/ 1000;

    Nip01Event text(
      NostrSigner from,
      NostrSigner to,
      int at, {
      String? content,
      List<List<String>> tags = const [],
    }) => Nip01Event(
      pubkey: from.publicKey,
      kind: kChatMessageKind,
      tags: [
        ['p', to.publicKey],
        ...tags,
      ],
      content: content ?? 'message $at',
      createdAt: start + at * 60,
    );

    /// A store as iolite wrote it before messages had headers.
    Future<LocalStore> storeWith(Iterable<Nip01Event> rumors) async {
      final store = newStore();
      await store.write(Tables.messages, {
        for (final rumor in rumors) rumor.id: rumor.toJsonString(),
      });
      return store;
    }

    Future<Device> openWith(Iterable<Nip01Event> rumors) async => open(
      identity: alice,
      dataKeys: [aliceData],
      dataRelays: const [],
      store: await storeWith(rumors),
    );

    test('only its latest messages are read, and the rest a page at a '
        'time', () async {
      final a = await openWith([
        for (var at = 0; at < 700; at++) text(bob, alice, at),
      ]);
      final conversation = a.chat.conversations.single;
      expect(conversation.headers, hasLength(700));
      expect(conversation.messages, hasLength(500));
      expect(conversation.messages.first.content, 'message 200');
      expect(a.chat.lastOf(conversation)!.content, 'message 699');
      expect(a.chat.unreadOf(conversation), 700);

      await a.chat.readOlder(conversation);
      expect(conversation.messages, hasLength(550));
      expect(conversation.messages.first.content, 'message 150');

      await a.chat.readBackTo(conversation, conversation.headers[3].id);
      expect(conversation.messages.first.content, 'message 0');
      expect(conversation.isWhole, isTrue);
      expect(
        [for (final message in conversation.messages) message.id],
        [for (final header in conversation.headers) header.id],
      );
    });

    test('a conversation left long ago still shows its last message, and '
        'whether the user wrote there', () async {
      final carol = _factory.createWithNewKeyPair();
      final a = await openWith([
        text(alice, carol, 0, content: 'first'),
        text(carol, alice, 1, content: 'last'),
        for (var at = 0; at < 600; at++) text(bob, alice, at + day),
      ]);
      final [recent, old] = a.chat.conversations;
      expect(a.chat.lastOf(old)!.content, 'last');
      expect(old.messages, hasLength(1));
      expect(a.chat.isRequest(old), isFalse);
      expect(a.chat.isRequest(recent), isTrue);
    });

    test('a search reads what was not', () async {
      final a = await openWith([
        text(bob, alice, 0, content: 'the needle'),
        for (var at = 1; at < 600; at++) text(bob, alice, at),
      ]);
      final query = SearchQuery('needle');
      SearchResults found(List<ChatMessage> older) => search(
        a.chat,
        query,
        namesOf: (_) => const [],
        notesName: 'Notes',
        older: older,
      );
      expect(found(const []).messages, isEmpty);

      final older = [
        await for (final some in searchOlder(a.chat, query)) ...some,
      ];
      expect(found(older).messages.single.content, 'the needle');
      // it was not brought back in memory
      expect(a.chat.conversations.single.messages, hasLength(500));

      a.chat.setBlocked(bob.publicKey, true);
      expect(found(older).messages, isEmpty);
    });

    test('an answer quotes a message that is further back', () async {
      final question = text(bob, alice, 0, content: 'how are you?');
      final a = await openWith([
        question,
        for (var at = 1; at < 600; at++) text(bob, alice, at),
        text(
          alice,
          bob,
          day,
          content: 'fine',
          tags: [
            ['e', question.id, '', 'reply'],
          ],
        ),
      ]);
      final conversation = a.chat.conversations.single;
      final answer = conversation.last!;
      expect(a.chat.isRead(question.id), isFalse);
      expect(a.chat.repliedTo(answer)!.content, 'how are you?');
    });

    test('an older message that comes in waits to be read, and is in its '
        'place', () async {
      final a = await openWith([
        for (var at = 1; at < 600; at++) text(bob, alice, at),
      ]);
      final conversation = a.chat.conversations.single;
      final wrap =
          await GiftWrap(
            signer: () => bob,
            eventVerifier: Bip340EventVerifier(),
            signerFactory: _factory,
          ).toGiftWrap(
            rumor: text(bob, alice, 0, content: 'the first'),
            recipientPubkey: alice.publicKey,
          );
      relay.publish(wrap);
      await until(() => conversation.headers.length == 600);
      expect(conversation.messages, hasLength(500));
      await a.chat.readBackTo(conversation, conversation.headers.first.id);
      expect(conversation.messages.first.content, 'the first');
    });

    test('a deletion reaches a message that was not read, and the one before '
        'the last shows when all that was read is gone', () async {
      final rumors = [for (var at = 0; at < 510; at++) text(bob, alice, at)];
      final a = await openWith(rumors);
      final conversation = a.chat.conversations.single;
      await a.chat.removeMessages([rumors.first.id]);
      expect(conversation.headers, hasLength(509));
      expect(await a.chat.store.messages(), hasLength(509));

      await a.chat.removeMessages([
        for (final message in conversation.messages) message.id,
      ]);
      expect(conversation.headers, hasLength(9));
      expect(a.chat.lastOf(conversation)!.content, 'message 9');
    });

    test('blocking who wrote last in a group shows the one before', () async {
      final carol = _factory.createWithNewKeyPair();
      Nip01Event inGroup(NostrSigner from, NostrSigner other, int at) => text(
        from,
        alice,
        at,
        tags: [
          ['p', other.publicKey],
        ],
      );
      final a = await openWith([
        inGroup(carol, bob, 0),
        for (var at = 1; at < 600; at++) inGroup(bob, carol, at),
      ]);
      final group = a.chat.conversations.single;
      a.chat.setBlocked(bob.publicKey, true);
      await until(() => a.chat.lastOf(group) != null);
      expect(a.chat.lastOf(group)!.content, 'message 0');
      expect(a.chat.unreadOf(group), 1);
    });

    test('a rotation copies what was not read too', () async {
      final store = await storeWith([
        for (var at = 0; at < 520; at++) text(alice, bob, at),
      ]);
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      await until(() => dataOf(relay, aliceData.publicKey).length == 520);
      expect(a.chat.conversations.single.messages, hasLength(500));
    });
  });

  group('pinned, muted and archived', () {
    test('a conversation is so on the other device, and the identity signs '
        'nothing', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({bob.publicKey}, 'hello');
      final conversation = a.chat.conversations.single;
      expect(a.chat.isPinned(conversation), isFalse);
      expect(a.chat.isMuted(conversation.id), isFalse);
      expect(a.chat.isArchived(conversation), isFalse);

      a.chat.setPinned(conversation, true);
      a.chat.mute(conversation.id, duration: const Duration(hours: 8));
      expect(a.chat.isPinned(conversation), isTrue);
      expect(a.chat.isMuted(conversation.id), isTrue);
      final ringsAt = a.chat.mutedUntil(conversation.id)!;
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      expect(ringsAt - now, closeTo(8 * 3600, 5));

      final other = await open(identity: alice, dataKeys: [aliceData]);
      await until(
        () =>
            other.chat.conversations.isNotEmpty &&
            other.chat.isPinned(other.chat.conversations.single) &&
            other.chat.mutedUntil(conversation.id) == ringsAt,
      );

      // archived, it leaves the pinned ones
      a.chat.setArchived(conversation, true);
      a.chat.mute(conversation.id);
      expect(a.chat.isArchived(conversation), isTrue);
      expect(a.chat.isPinned(conversation), isFalse);
      expect(a.chat.mutedUntil(conversation.id), isNull);
      expect(a.chat.isMuted(conversation.id), isTrue);
      await until(() {
        final theirs = other.chat.conversations.single;
        return other.chat.isArchived(theirs) &&
            !other.chat.isPinned(theirs) &&
            other.chat.isMuted(theirs.id) &&
            other.chat.mutedUntil(theirs.id) == null;
      });

      a.chat.unmute(conversation.id);
      a.chat.setArchived(conversation, false);
      expect(a.chat.isMuted(conversation.id), isFalse);
      expect(a.chat.isArchived(conversation), isFalse);
      final byIdentity = relay.matchingEvents(
        Filter(authors: [alice.publicKey]),
      );
      expect(byIdentity.map((event) => event.kind).toSet(), {10002, 10050});
    });

    test('an archived conversation comes back when a message comes, unless '
        'it is muted', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final b = await open(identity: bob, dataKeys: [bobData]);
      await b.chat.send({alice.publicKey}, 'one');
      await until(() => contentsOf(a).length == 1);
      final conversation = a.chat.conversations.single;

      a.chat.setArchived(conversation, true);
      expect(a.chat.isArchived(conversation), isTrue);
      await b.chat.send({alice.publicKey}, 'two');
      await until(() => contentsOf(a).length == 2);
      expect(a.chat.isArchived(conversation), isFalse);

      a.chat.setArchived(conversation, true);
      a.chat.mute(conversation.id, duration: const Duration(hours: 1));
      await b.chat.send({alice.publicKey}, 'three');
      await until(() => contentsOf(a).length == 3);
      expect(a.chat.isArchived(conversation), isTrue);

      // once the mute ends, what came meanwhile brings it back, and the list
      // hears of it
      a.chat.mute(conversation.id, duration: const Duration(seconds: 1));
      var told = false;
      a.chat.addListener(() => told = true);
      await until(() => told && !a.chat.isMuted(conversation.id));
      expect(a.chat.isArchived(conversation), isFalse);
    });

    test(
      'a message is forwarded as a new one, without what it answered',
      () async {
        final carol = _factory.createWithNewKeyPair();
        (await relayListsOf(relay, carol)).forEach(relay.publish);
        final a = await open(identity: alice, dataKeys: [aliceData]);
        final b = await open(identity: bob, dataKeys: [bobData]);
        await b.chat.send({alice.publicKey}, 'question');
        await until(() => contentsOf(a).length == 1);
        final withBob = a.chat.conversations.single;
        final question = withBob.messages.single;
        await a.chat.send(
          {bob.publicKey},
          'answer :soapbox:',
          replyTo: question,
        );
        final answer = named(withBob, 'answer :soapbox:');
        expect(a.chat.canForward(answer), isTrue);

        await a.chat.forward(answer, {carol.publicKey});
        final withCarol = a.chat.conversationWith({carol.publicKey});
        final forwarded = withCarol.messages.single;
        expect(forwarded.id, isNot(answer.id));
        expect(forwarded.content, 'answer :soapbox:');
        expect(forwarded.replyTo, isNull);
        expect(withBob.messages, hasLength(2));
        await until(() => wrapsFor(relay, carol.publicKey).length == 1);
      },
    );

    test('a custom emoji keeps its image once forwarded', () async {
      final carol = _factory.createWithNewKeyPair();
      (await relayListsOf(relay, carol)).forEach(relay.publish);
      final a = await open(identity: alice, dataKeys: [aliceData]);
      relay.publish(
        await wrapFrom(
          bob,
          alice.publicKey,
          kind: kChatMessageKind,
          tags: [
            ['p', alice.publicKey],
            ['emoji', 'soapbox', 'https://example.com/soapbox.png'],
            ['emoji', 'unused', 'https://example.com/unused.png'],
          ],
          content: 'look :soapbox:',
        ),
      );
      await until(() => contentsOf(a).length == 1);
      final received = a.chat.conversations.single.messages.single;

      await a.chat.forward(received, {carol.publicKey});
      final forwarded = a.chat.conversationWith({carol.publicKey}).last!;
      expect(customEmojisOf(forwarded.rumor), {
        'soapbox': Uri.parse('https://example.com/soapbox.png'),
      });
    });
  });

  test('without a reachable data key the device cannot write', () async {
    final a = await open(
      identity: alice,
      dataKeys: [],
      list: DataKeyList(
        keys: [DataKey(pubkey: aliceData.publicKey, scope: kDmScope)],
      ),
    );
    expect(a.chat.canWrite, isFalse);
    expect(a.chat.unreachableKeys.single.pubkey, aliceData.publicKey);
    expect(() => a.chat.send({bob.publicKey}, 'x'), throwsStateError);
    expect(() => a.chat.setBlocked(bob.publicKey, true), throwsStateError);
    expect(() => a.chat.describe(bob.publicKey, name: 'x'), throwsStateError);
    expect(() => a.chat.setDisappearAfter('any', 60), throwsStateError);
    final conversation = a.chat.conversationWith({bob.publicKey});
    expect(() => a.chat.setPinned(conversation, true), throwsStateError);
    expect(() => a.chat.mute(conversation.id), throwsStateError);
    expect(() => a.chat.setArchived(conversation, true), throwsStateError);
  });
}
