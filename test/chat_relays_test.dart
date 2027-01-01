import 'dart:convert';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_store.dart';
import 'package:iolite/src/chat/deliveries.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/data_keys/data_events.dart';
import 'package:iolite/src/data_keys/data_key_list.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';
import 'package:iolite/src/wrap_work.dart';

import 'chat_devices.dart';
import 'moody_signer.dart';
import 'quick_delays.dart';
import 'trusting_relay.dart';

const _factory = Bip340SignerFactory();

void main() {
  useChatDevices();

  group('data relays', () {
    late MockRelay one, two;

    setUp(() async {
      one = MockRelay();
      two = MockRelay();
      await one.start();
      await two.start();
    });

    tearDown(() async {
      await one.stop();
      await two.stop();
    });

    Set<String> idsOn(MockRelay relay) => {
      for (final event in dataOf(relay, aliceData.publicKey)) event.id,
    };

    /// Alice with a message to Bob and a draft, on her data relay.
    Future<(Device, Conversation)> withData({LocalStore? store}) async {
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [one.url],
        store: store,
      );
      final conversation = a.chat.conversationWith({bob.publicKey});
      a.chat.setDraft(conversation.id, 'a draft');
      await a.chat.send({bob.publicKey}, 'hello');
      await until(() => idsOn(one).length == 2);
      return (a, conversation);
    }

    test('the data goes to them alone', () async {
      await withData();
      expect(dataOf(relay, aliceData.publicKey), isEmpty);
      expect(one.events.map((event) => event.pubkey).toSet(), {
        aliceData.publicKey,
      });
    });

    test('a new one gets the same events, the old one being gone', () async {
      final (a, conversation) = await withData();
      final ids = idsOn(one);
      await one.stop();

      a.chat.setDataRelays([two.url]);
      await until(() => idsOn(two).length == 2);
      expect(idsOn(two), ids);

      final other = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [two.url],
      );
      await until(
        () =>
            contentsOf(other).isNotEmpty &&
            other.chat.draft(conversation.id) == 'a draft',
      );
      expect(contentsOf(other), ['hello']);
    });

    test('what is written during a change reaches the new one', () async {
      final (a, _) = await withData();
      final sent = [
        for (var i = 0; i < 5; i++) a.chat.send({bob.publicKey}, 'message $i'),
      ];
      a.chat.setDataRelays([two.url]);
      await Future.wait(sent);
      await until(() => idsOn(two).length == 7);
    });

    test('a change made while the app was closed is followed', () async {
      final store = newStore();
      await withData(store: store);
      final ids = idsOn(one);
      await devices.removeLast().close();

      await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [one.url, two.url],
        store: store,
      );
      await until(() => idsOn(two).length == 2);
      expect(idsOn(two), ids);
    });

    test('a device copies what another one wrote too', () async {
      await withData();
      final other = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [one.url],
      );
      await until(() => contentsOf(other).isNotEmpty);
      await until(() => other.chat.conversations.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      other.chat.setDataRelays([two.url]);
      await until(() => idsOn(two).length == 2);
      expect(idsOn(two), idsOn(one));
    });

    test('without any, the data waits on this device', () async {
      final store = newStore();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [],
        store: store,
      );
      await a.chat.send({bob.publicKey}, 'hello');
      await until(() => wrapsFor(relay, bob.publicKey).isNotEmpty);
      await devices.removeLast().close();

      final again = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [],
        store: store,
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      for (final relay in [relay, one, two]) {
        expect(dataOf(relay, aliceData.publicKey), isEmpty);
      }
      again.chat.setDataRelays([one.url]);
      await until(() => idsOn(one).isNotEmpty);
      expect(idsOn(one), (await store.readAll(Tables.dataEvents)).keys.toSet());
    });

    test('what was deleted is not copied', () async {
      final store = newStore();
      final (a, conversation) = await withData(store: store);
      final copy = (await a.chat.store.copies()).values.single.values.single;
      await a.chat.deleteMessage(named(conversation, 'hello'));
      a.chat.setDataRelays([two.url]);
      // the draft and the deletion, then that the conversation stays accepted
      await until(() => idsOn(two).length >= 2);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(idsOn(two), isNot(contains(copy)));
      expect(await store.read(Tables.dataEvents, copy), isNull);
    });

    test('what disappears leaves the copy this device keeps', () async {
      final store = newStore();
      final (a, conversation) = await withData(store: store);
      a.chat.setDisappearAfter(conversation.id, 2);
      await a.chat.send({bob.publicKey}, 'for a second');
      final copies = await a.chat.store.copies();
      final copy =
          copies[named(conversation, 'for a second').id]!.values.single;
      expect(await store.read(Tables.dataEvents, copy), isNotNull);
      await until(() => contentsOf(a).length == 1);
      await until(
        () async => await store.read(Tables.dataEvents, copy) == null,
      );
      // before the store, which it still writes to
      await devices.removeLast().close();
    });

    test('what was written before the events were kept is written '
        'again', () async {
      final store = newStore();
      final (_, conversation) = await withData(store: store);
      await devices.removeLast().close();
      final kept = await store.readAll(Tables.dataEvents);
      await store.delete(Tables.dataEvents, kept.keys);
      await store.delete(Tables.privateRelays, ['filled']);

      await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [two.url],
        store: store,
      );
      await until(() => idsOn(two).length == 2);
      final other = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [two.url],
      );
      await until(
        () =>
            contentsOf(other).isNotEmpty &&
            other.chat.draft(conversation.id) == 'a draft',
      );
    });

    test('the events of a key that left the list stay behind', () async {
      final second = _factory.createWithNewKeyPair();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData, second],
        dataRelays: [one.url],
      );
      await a.chat.send({bob.publicKey}, 'hello');
      await until(() => idsOn(one).isNotEmpty);
      a.chat.updateList(a.chat.list.withoutKey(aliceData.publicKey, kDmScope));
      a.chat.setDataRelays([two.url]);
      await until(() => dataOf(two, second.publicKey).isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(idsOn(two), isEmpty);
    });

    test('one that refuses the data key says so until it takes it', () async {
      final store = newStore();
      two.rejectEventsWith = 'restricted: not a member';
      final (a, conversation) = await withData(store: store);
      a.chat.setDataRelays([one.url, two.url]);
      await until(() => a.chat.dataRelayRefusals.isNotEmpty);
      expect(a.chat.dataRelayRefusals, {two.url: 'restricted: not a member'});

      // it is known at the next launch too
      await devices.removeLast().close();
      final again = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [one.url, two.url],
        store: store,
      );
      expect(again.chat.dataRelayRefusals.keys, [two.url]);

      await again.chat.retryDataRelays();
      await until(() => again.chat.dataRelayRefusals.isNotEmpty);
      expect(idsOn(two), isEmpty);

      two.rejectEventsWith = null;
      await again.chat.retryDataRelays();
      await until(() => idsOn(two).length == 2);
      expect(idsOn(two), idsOn(one));
      expect(again.chat.draft(conversation.id), 'a draft');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(again.chat.dataRelayRefusals, isEmpty);
    });

    test('one that takes the data key at last gets what it missed', () async {
      two.rejectEventsWith = 'blocked: not on the white list';
      final (a, _) = await withData();
      a.chat.setDataRelays([one.url, two.url]);
      await until(() => a.chat.dataRelayRefusals.isNotEmpty);

      two.rejectEventsWith = null;
      await a.chat.send({bob.publicKey}, 'again');
      await until(
        () =>
            two
                .matchingEvents(
                  Filter(
                    kinds: [kDataRecordKind],
                    authors: [aliceData.publicKey],
                  ),
                )
                .length ==
            2,
      );
    });

    test('one that does not serve the data key says so', () async {
      two.closeRequestsWith = 'restricted: members only';
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [one.url, two.url],
      );
      await until(() => a.chat.dataRelayRefusals.isNotEmpty);
      expect(a.chat.dataRelayRefusals, {two.url: 'restricted: members only'});

      two.closeRequestsWith = null;
      await a.chat.retryDataRelays();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(a.chat.dataRelayRefusals, isEmpty);
    });

    test('one that does not answer refuses nothing', () async {
      await two.stop();
      final (a, _) = await withData();
      a.chat.setDataRelays([one.url, two.url]);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(a.chat.dataRelayRefusals, isEmpty);
    });

    test('one that is gone says so until it is back', () async {
      final port = Uri.parse(two.url).port;
      await two.stop();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [one.url, two.url],
      );
      await until(() => a.chat.goneDataRelays.isNotEmpty);
      expect(a.chat.goneDataRelays, {two.url});
      expect(a.chat.goneMessageRelays, isEmpty);

      two = MockRelay(port: port);
      await two.start();
      a.chat.reconnect();
      await until(() => a.chat.goneDataRelays.isEmpty);
    });

    group('checks:', () {
      late LocalStore store;

      Future<Device> launch() => open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [one.url],
        store: store,
      );

      Future<Map<String, Object?>?> lastCheck() async {
        final saved = await store.read(Tables.privateRelays, 'checks');
        if (saved == null) return null;
        return (jsonDecode(saved) as Map)[one.url] as Map<String, Object?>?;
      }

      /// Until the check that this launch makes is over.
      Future<Device> launchAndCheck() async {
        final before = (await lastCheck())?['at'];
        final device = await launch();
        await until(() async => (await lastCheck())?['at'] != before);
        return device;
      }

      Future<void> quit() => devices.removeLast().close();

      setUp(() => store = newStore());

      test('one that lost the data gets it back', () async {
        await withData(store: store);
        final ids = idsOn(one);
        await quit();
        one.events.clear();

        final a = await launch();
        await until(() => idsOn(one).length == 2);
        expect(idsOn(one), ids);
        expect(a.chat.forgetfulDataRelays, isEmpty);
      });

      test('one that lost a part of it gets that back', () async {
        await withData(store: store);
        final ids = idsOn(one);
        await quit();
        one.events.removeWhere((event) => event.kind == kDataStateKind);

        await launch();
        await until(() => idsOn(one).length == 2);
        expect(idsOn(one), ids);
      });

      test('one that keeps losing it is said not to keep it, until it is '
          'tried again', () async {
        await withData(store: store);
        await quit();
        for (final isLast in [false, true]) {
          // it shows that it has them
          await launchAndCheck();
          await quit();
          one.events.clear();
          final a = await launchAndCheck();
          expect(a.chat.forgetfulDataRelays, isLast ? {one.url} : isEmpty);
          if (!isLast) await until(() => idsOn(one).length == 2);
          await quit();
        }

        // it is known at the next launch too
        final a = await launch();
        expect(a.chat.forgetfulDataRelays, {one.url});
        expect(a.chat.dataRelayRefusals, isEmpty);
        expect(idsOn(one), isEmpty);

        await a.chat.retryDataRelays();
        await until(() => idsOn(one).length == 2);
        expect(a.chat.forgetfulDataRelays, isEmpty);
      });

      test(
        'one that takes events and serves none does not keep them',
        () async {
          final a = await withData(store: store).then((opened) => opened.$1);
          one.onMessage = (_, message) {
            one.events.clear();
            return false;
          };
          for (var i = 0; i < 20 && a.chat.forgetfulDataRelays.isEmpty; i++) {
            await one.dropConnections();
            a.chat.updateList(a.chat.list);
            await Future<void>.delayed(const Duration(milliseconds: 500));
          }
          expect(a.chat.forgetfulDataRelays, {one.url});
        },
      );

      test('what another device did not send there yet is not lost', () async {
        await withData(store: store);
        await quit();
        await launchAndCheck();
        // what this device read elsewhere
        final foreign = await sealData(
          aliceData,
          kind: kDataRecordKind,
          content: const {},
          createdAt: 1,
        );
        for (var i = 0; i < 3; i++) {
          await quit();
          one.events.removeWhere((event) => event.id == foreign.id);
          await store.write(Tables.dataEvents, {
            foreign.id: foreign.toJsonString(),
          });
          final a = await launch();
          await until(() => idsOn(one).contains(foreign.id));
          expect(a.chat.forgetfulDataRelays, isEmpty);
          expect((await lastCheck())?['hasLost'] ?? false, isFalse);
        }
      });

      test('one that does not answer is left as it is', () async {
        await withData(store: store);
        await quit();
        await launchAndCheck();
        final before = await lastCheck();
        await quit();
        one.answerRequests = false;
        one.events.clear();

        final a = await launch();
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(await lastCheck(), before);
        expect(a.chat.forgetfulDataRelays, isEmpty);
        expect(idsOn(one), isEmpty);
      });
    });
  });

  group('message relays', () {
    List<Nip01Event> listsOn(MockRelay relay) => relay.matchingEvents(
      Filter(kinds: [10050], authors: [alice.publicKey]),
    );

    Future<Nip01Event> listOf(List<MockRelay> relays, {int later = 1}) =>
        alice.sign(
          Nip01Event(
            pubkey: alice.publicKey,
            kind: 10050,
            tags: [
              for (final relay in relays) ['relay', relay.url],
            ],
            content: '',
            createdAt: listsOn(relay).single.createdAt + later,
          ),
        );

    Future<MockRelay> anInbox({bool answers = true}) async {
      final inbox = MockRelay(answerEvents: answers);
      await inbox.start();
      addTearDown(inbox.stop);
      return inbox;
    }

    test('a new list reaches them before the senders find it', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final before = listsOn(relay).single.id;
      final inbox = await anInbox(answers: false);

      await a.chat.publishDmRelays([inbox.url]);
      await until(() => listsOn(inbox).isNotEmpty);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(listsOn(relay).single.id, before);

      // a relay that says nothing does not hold it back for long
      await until(() => listsOn(relay).single.id != before);
      expect(listsOn(relay).single.id, listsOn(inbox).single.id);
    });

    test('one known to be down does not hold a new list back', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final down = await anInbox();
      await down.stop();

      await a.chat.publishDmRelays([down.url]);
      final first = listsOn(relay).single.id;
      // another relay has to answer meanwhile, or the queue thinks it is offline
      await a.chat.send({bob.publicKey}, 'hello');
      await until(() => listsOn(relay).single.id != first);

      final second = listsOn(relay).single.id;
      final held = Stopwatch()..start();
      await a.chat.publishDmRelays([down.url]);
      await until(() => listsOn(relay).single.id != second);
      expect(held.elapsed, lessThan(quickPublish));
    });

    test('closing right after a new list still sends it everywhere', () async {
      final inbox = await anInbox(answers: false);
      final before = listsOn(relay).single.id;
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.publishDmRelays([inbox.url]);
      devices.remove(a);
      final closing = Stopwatch()..start();
      await a.chat.close();
      expect(closing.elapsed, lessThan(quickPublish));
      await until(() => listsOn(relay).single.id != before);
      await a.queue.dispose();
      await a.relayManager.dispose();
    });

    test('those that lack the list get it at launch, unsigned again', () async {
      final inbox = await anInbox();
      final chosen = await listOf([relay, inbox]);
      relay.publish(chosen);

      await open(
        identity: _factory.readOnly(alice.publicKey),
        dataKeys: [aliceData],
      );
      await until(() => listsOn(inbox).isNotEmpty);
      expect(listsOn(inbox).single.id, chosen.id);
      expect(relay.receivedEvents.where((e) => e.kind == 10050), isEmpty);
    });

    test(
      'a list the senders did not get goes out at the next launch',
      () async {
        final store = newStore();
        final newer = await listOf([relay], later: 10);
        await ChatStore(store).putMessageRelays(newer);
        await open(identity: alice, dataKeys: [aliceData], store: store);
        await until(() => listsOn(relay).single.id == newer.id);
      },
    );

    test('a list the relays lost goes out again at the next launch, as it '
        'was', () async {
      final store = newStore();
      final chosen = await listOf([relay], later: 10);
      await ChatStore(store).putMessageRelays(chosen);
      relay.events.removeWhere((event) => event.kind == 10050);
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      await until(() => listsOn(relay).isNotEmpty);
      expect(listsOn(relay).single.id, chosen.id);
      expect(a.chat.hasDmRelays, isTrue);
    });

    test(
      'one that does not serve the identity says so until it does',
      () async {
        final a = await open(identity: alice, dataKeys: [aliceData]);
        await until(() => a.chat.servesIdentity(relay.url));
        expect(a.chat.messageRelayRefusals, isEmpty);

        final other = MockRelay();
        await other.start();
        addTearDown(other.stop);
        other.closeRequestsWith = 'restricted: members only';
        await a.chat.publishDmRelays([relay.url, other.url]);
        await until(() => a.chat.messageRelayRefusals.isNotEmpty);
        expect(a.chat.messageRelayRefusals, {
          other.url: 'restricted: members only',
        });
        expect(a.chat.servesIdentity(other.url), isFalse);
        expect(a.chat.dataRelayRefusals, isEmpty);

        other.closeRequestsWith = null;
        a.chat.retryMessageRelays();
        await until(() => a.chat.servesIdentity(other.url));
        expect(a.chat.messageRelayRefusals, isEmpty);

        // one that left the list refuses nothing any more
        other.closeRequestsWith = 'restricted: members only';
        a.chat.retryMessageRelays();
        await until(() => a.chat.messageRelayRefusals.isNotEmpty);
        await a.chat.publishDmRelays([relay.url]);
        expect(a.chat.messageRelayRefusals, isEmpty);
      },
    );

    test('one that does not answer refuses nothing', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final gone = MockRelay();
      await a.chat.publishDmRelays([relay.url, gone.url]);
      await until(() => a.chat.servesIdentity(relay.url));
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(a.chat.messageRelayRefusals, isEmpty);
      expect(a.chat.servesIdentity(gone.url), isFalse);
    });

    test('one that is gone says so while another one answers', () async {
      final other = MockRelay();
      await other.start();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.publishDmRelays([relay.url, other.url]);
      await until(() => a.chat.servesIdentity(other.url));
      await devices.removeLast().close();
      await other.stop();

      final again = await open(identity: alice, dataKeys: [aliceData]);
      await until(() => again.chat.goneMessageRelays.isNotEmpty);
      expect(again.chat.goneMessageRelays, {other.url});
      expect(again.chat.messageRelayRefusals, isEmpty);
    });

    test('none is gone for a device that is offline', () async {
      final store = newStore();
      await open(identity: alice, dataKeys: [aliceData], store: store);
      await until(() async => await ChatStore(store).messageRelays() != null);
      await devices.removeLast().close();
      await relay.stop();

      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      expect(a.chat.identityRelays, [relay.url]);
      await Future<void>.delayed(const Duration(seconds: 8));
      expect(a.chat.goneMessageRelays, isEmpty);
      expect(a.chat.goneDataRelays, isEmpty);
      expect(await ChatStore(store).silentRelays(), isEmpty);
    });

    test(
      'an ignored event is never opened, at the next launch either',
      () async {
        final store = newStore();
        final giftWrap = GiftWrap(
          signer: () => bob,
          eventVerifier: Bip340EventVerifier(),
          signerFactory: _factory,
        );
        Future<Nip01Event> messageToAlice(String content) async =>
            giftWrap.toGiftWrap(
              rumor: giftWrap.createRumor(
                content: content,
                kind: kChatMessageKind,
                tags: [
                  ['p', alice.publicKey],
                ],
              ),
              recipientPubkey: alice.publicKey,
            );
        final a = await open(
          identity: alice,
          dataKeys: [aliceData],
          store: store,
        );
        final ignored = await messageToAlice('ignored');
        await a.chat.ignore(ignored.id);
        relay
          ..publish(ignored)
          ..publish(await messageToAlice('read'));
        await until(() => contentsOf(a).isNotEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(contentsOf(a), ['read']);

        await devices.removeLast().close();
        final again = await open(
          identity: alice,
          dataKeys: [aliceData],
          store: store,
        );
        await until(() => again.chat.servesIdentity(relay.url));
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(contentsOf(again), ['read']);
      },
    );
  });

  group('relays of the relay list', () {
    late MockRelay listed;

    setUp(() async {
      listed = MockRelay();
      await listed.start();
    });

    tearDown(() => listed.stop());

    Future<Nip01Event> messageTo(NostrSigner recipient, String content) {
      final giftWrap = GiftWrap(
        signer: () => bob,
        eventVerifier: Bip340EventVerifier(),
        signerFactory: _factory,
      );
      return giftWrap.toGiftWrap(
        rumor: giftWrap.createRumor(
          content: content,
          kind: kChatMessageKind,
          tags: [
            ['p', recipient.publicKey],
          ],
        ),
        recipientPubkey: recipient.publicKey,
      );
    }

    Future<Nip01Event> relayListOf(
      NostrSigner user,
      List<MockRelay> relays,
    ) async {
      final current = relay.matchingEvents(
        Filter(kinds: [10002], authors: [user.publicKey]),
      );
      return user.sign(
        Nip01Event(
          pubkey: user.publicKey,
          kind: 10002,
          tags: [
            for (final relay in relays) ['r', relay.url],
          ],
          content: '',
          createdAt: current.isEmpty ? null : current.single.createdAt + 1,
        ),
      );
    }

    test('without a kind 10050, the messages left there are read, and a '
        'removal deletes them there', () async {
      final carol = _factory.createWithNewKeyPair();
      relay.publish(await relayListOf(carol, [listed]));
      final wrap = await messageTo(carol, 'sent by another client');
      listed.publish(wrap);

      final c = await open(
        identity: carol,
        dataKeys: [_factory.createWithNewKeyPair()],
      );
      await until(() => contentsOf(c).isNotEmpty);
      expect(contentsOf(c), ['sent by another client']);
      expect(c.chat.hasDmRelays, isFalse);
      expect(c.chat.identityRelays, isEmpty);

      await c.chat.removeConversation(c.chat.conversations.single);
      await until(() => wrapsFor(listed, carol.publicKey).isEmpty);
      final deletion = listed
          .matchingEvents(
            Filter(kinds: [kDeletionKind], authors: [carol.publicKey]),
          )
          .single;
      expect(deletion.getFirstTag('e'), wrap.id);
    });

    test('one that refuses the identity says nothing', () async {
      listed.closeRequestsWith = 'restricted: members only';
      var asked = false;
      listed.onMessage = (_, message) {
        if (message.first == 'REQ') asked = true;
        return false;
      };
      relay.publish(await relayListOf(alice, [relay, listed]));
      relay.publish(await messageTo(alice, 'on the message relay'));

      final a = await open(identity: alice, dataKeys: [aliceData]);
      await until(() => contentsOf(a).isNotEmpty);
      await until(() => asked);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(a.chat.identityRelays, [relay.url]);
      expect(a.chat.messageRelayRefusals, isEmpty);
      expect(a.chat.servesIdentity(listed.url), isFalse);
    });

    test('a relay list published here is read at once', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      listed.publish(await messageTo(alice, 'elsewhere'));
      await until(() => a.chat.servesIdentity(relay.url));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(contentsOf(a), isEmpty);

      await a.chat.useRelayList(await relayListOf(alice, [relay, listed]));
      await until(() => contentsOf(a).isNotEmpty);
      expect(contentsOf(a), ['elsewhere']);
      expect(a.chat.identityRelays, [relay.url]);
      // it is only looked at
      expect(a.chat.servesIdentity(listed.url), isFalse);
    });
  });

  group('deliveries', () {
    late NostrSigner carol;
    late MockRelay hers;

    setUp(() {
      carol = _factory.createWithNewKeyPair();
      hers = MockRelay();
    });

    tearDown(() => hers.stop());

    Future<void> carolListsHerRelay() async {
      for (final list in await relayListsOf(hers, carol)) {
        relay.publish(list);
      }
    }

    test('a message to someone without message relays is not sent, until they '
        'have some', () async {
      await hers.start();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final conversation = a.chat.conversationWith({carol.publicKey});
      expect(a.chat.canReach(conversation), isTrue);

      await a.chat.findMessageRelays({carol.publicKey});
      expect(a.chat.unreachableIn(conversation), {carol.publicKey});
      expect(a.chat.canReach(conversation), isFalse);

      await a.chat.send({carol.publicKey}, 'hello');
      final sent = conversation.last!;
      Map<String, DeliveryState> missed() => a.chat.deliveries.of(sent.id);
      await until(() => missed()[carol.publicKey] == DeliveryState.failed);
      await a.chat.sendAgain(sent);
      expect(missed(), {carol.publicKey: DeliveryState.failed});
      expect(wrapsFor(relay, carol.publicKey), isEmpty);

      // the answer that she has none is younger than the fetchers trust
      await carolListsHerRelay();
      await a.chat.sendAgain(sent);
      await until(() => missed().isEmpty);
      expect(wrapsFor(hers, carol.publicKey), hasLength(1));
      expect(a.chat.canReach(conversation), isTrue);
    });

    test('the relays a stranger names are not asked before the user accepts '
        'them', () async {
      await hers.start();
      final [relayList, messageRelays] = await relayListsOf(hers, carol);
      relay.publish(relayList);
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.receive(
        await wrapFrom(
          carol,
          alice.publicKey,
          kind: 14,
          tags: [
            ['p', alice.publicKey],
          ],
          content: 'hello',
        ),
      );
      final conversation = a.chat.conversations.single;
      expect(a.chat.isRequest(conversation), isTrue);

      await a.chat.findMessageRelays({carol.publicKey});
      expect(hers.clients, isEmpty);
      // not found is not known: the user may answer
      expect(a.chat.canReach(conversation), isTrue);

      a.chat.accept(conversation);
      await a.chat.findMessageRelays({carol.publicKey});
      expect(hers.clients, isNotEmpty);
      expect(a.chat.unannouncedIn(conversation), {carol.publicKey});

      hers.publish(messageRelays);
      await a.chat.findMessageRelays({carol.publicKey}, refresh: true);
      expect(a.chat.unannouncedIn(conversation), isEmpty);
      expect(a.chat.canReach(conversation), isTrue);
    });

    Future<Nip01Event> listOf(int kind, List<List<String>> tags) => carol.sign(
      Nip01Event(pubkey: carol.publicKey, kind: kind, tags: tags, content: ''),
    );

    test('without a kind 10050, a message goes to the relays the kind 10002 '
        'reads, and is read there', () async {
      await hers.start();
      final written = MockRelay();
      final announced = MockRelay();
      await written.start();
      await announced.start();
      addTearDown(written.stop);
      addTearDown(announced.stop);
      relay.publish(
        await listOf(10002, [
          ['r', hers.url, 'read'],
          ['r', written.url, 'write'],
        ]),
      );
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final conversation = a.chat.conversationWith({carol.publicKey});
      await a.chat.findMessageRelays({carol.publicKey});
      expect(a.chat.canReach(conversation), isTrue);
      expect(a.chat.unreachableIn(conversation), isEmpty);
      expect(a.chat.unannouncedIn(conversation), {carol.publicKey});

      await a.chat.send({carol.publicKey}, 'hello');
      final sent = conversation.last!;
      await until(() => a.chat.deliveries.of(sent.id).isEmpty);
      expect(wrapsFor(hers, carol.publicKey), hasLength(1));
      expect(wrapsFor(written, carol.publicKey), isEmpty);
      expect(wrapsFor(relay, carol.publicKey), isEmpty);

      final c = await open(
        identity: carol,
        dataKeys: [_factory.createWithNewKeyPair()],
      );
      await until(() => c.chat.conversations.isNotEmpty);
      expect(
        [for (final m in c.chat.conversations.single.messages) m.content],
        ['hello'],
      );

      // once she says it, nothing goes elsewhere
      written.publish(
        await listOf(10050, [
          ['relay', announced.url],
        ]),
      );
      await a.chat.findMessageRelays({carol.publicKey}, refresh: true);
      expect(a.chat.unannouncedIn(conversation), isEmpty);
      await a.chat.send({carol.publicKey}, 'still there?');
      await until(() => wrapsFor(announced, carol.publicKey).isNotEmpty);
      expect(wrapsFor(hers, carol.publicKey), hasLength(1));
    });

    test('a kind 10050 that names no relay is a refusal', () async {
      await hers.start();
      relay.publish(
        await listOf(10002, [
          ['r', hers.url],
        ]),
      );
      relay.publish(await listOf(10050, const []));
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final conversation = a.chat.conversationWith({carol.publicKey});
      await a.chat.findMessageRelays({carol.publicKey});
      expect(a.chat.canReach(conversation), isFalse);
      expect(a.chat.unannouncedIn(conversation), isEmpty);

      await a.chat.send({carol.publicKey}, 'hello');
      final sent = conversation.last!;
      await until(
        () =>
            a.chat.deliveries.of(sent.id)[carol.publicKey] ==
            DeliveryState.failed,
      );
      expect(wrapsFor(hers, carol.publicKey), isEmpty);
    });

    test('a group tells who a message did not reach', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final others = {bob.publicKey, carol.publicKey};
      final conversation = a.chat.conversationWith(others);
      await a.chat.findMessageRelays(others);
      expect(a.chat.unreachableIn(conversation), {carol.publicKey});
      expect(a.chat.canReach(conversation), isTrue);

      await a.chat.send(others, 'hello both');
      final sent = conversation.last!;
      await until(() => wrapsFor(relay, bob.publicKey).isNotEmpty);
      await until(
        () => mapEquals(a.chat.deliveries.of(sent.id), {
          carol.publicKey: DeliveryState.failed,
        }),
      );
    });

    test('a message a relay refused is sent again as it was', () async {
      await hers.start();
      hers.rejectEventsWith = 'blocked: not today';
      await carolListsHerRelay();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({carol.publicKey}, 'hello');
      final sent = a.chat.conversations.single.last!;
      Map<String, DeliveryState> missed() => a.chat.deliveries.of(sent.id);
      await until(() => missed()[carol.publicKey] == DeliveryState.failed);
      final wrapId = a.chat.deliveries.wrapOf(sent.id, carol.publicKey);

      hers.rejectEventsWith = null;
      await a.chat.sendAgain(sent);
      await until(() => missed().isEmpty);
      expect(wrapsFor(hers, carol.publicKey).single.id, wrapId);
    });

    test('a relay that wants senders to authenticate takes a message, and does '
        'not learn who sent it', () async {
      await hers.start();
      hers.requireAuthForEvents = true;
      await carolListsHerRelay();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({carol.publicKey}, 'hello');
      await a.chat.send({carol.publicKey}, 'still there?');
      await until(() => wrapsFor(hers, carol.publicKey).length == 2);

      final senders = [
        for (final message in hers.received('AUTH'))
          Nip01Event.fromJson(message[1] as Map).pubkey,
      ];
      expect(
        senders,
        unorderedEquals([
          for (final wrap in wrapsFor(hers, carol.publicKey)) wrap.pubkey,
        ]),
      );
      expect(senders, isNot(contains(alice.publicKey)));
    });

    test('a relay that only takes messages from people it knows gets them once '
        'the user lets it know who writes', () async {
      await hers.start();
      takeWrapsFrom(hers, {alice.publicKey});
      await carolListsHerRelay();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      final laptop = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({carol.publicKey}, 'hello');
      final sent = a.chat.conversations.single.last!;
      await until(() => a.chat.relaysAskingWho(sent).isNotEmpty);
      final asking = a.chat.relaysAskingWho(sent);
      expect(asking, {
        carol.publicKey: {hers.url},
      });
      expect(authenticatedOn(hers), isNot(contains(alice.publicKey)));
      final wrapId = a.chat.deliveries.wrapOf(sent.id, carol.publicKey);

      await a.chat.sendOpenly(sent, asking);
      await until(() => a.chat.hasArrived(sent));
      expect(wrapsFor(hers, carol.publicKey).single.id, wrapId);
      expect(a.chat.relaysAskingWho(sent), isEmpty);

      await until(
        () => laptop.chat.relaysOpenTo(carol.publicKey).contains(hers.url),
      );
      final states = <DeliveryState?>{};
      void note() => states.addAll([
        for (final message in laptop.chat.conversations.single.messages)
          laptop.chat.deliveries.of(message.id)[carol.publicKey],
      ]);
      laptop.chat.addListener(note);
      await laptop.chat.send({carol.publicKey}, 'from the laptop');
      await until(() => wrapsFor(hers, carol.publicKey).length == 2);
      await until(
        () => laptop.chat
            .deliveriesOf(
              named(laptop.chat.conversations.single, 'from the laptop').id,
            )
            .isEmpty,
      );
      expect(states, isNot(contains(DeliveryState.failed)));
    });

    test('a relay that refuses the user too is not offered again', () async {
      await hers.start();
      takeWrapsFrom(hers, const {});
      await carolListsHerRelay();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({carol.publicKey}, 'hello');
      final sent = a.chat.conversations.single.last!;
      await until(() => a.chat.relaysAskingWho(sent).isNotEmpty);
      await a.chat.send({carol.publicKey}, 'anyone?');
      final before = named(a.chat.conversations.single, 'anyone?');
      await until(() => a.chat.relaysAskingWho(before).isNotEmpty);
      bool knowsWhoWrote(ChatMessage message) =>
          a.chat.deliveries.isOpenTo(hers.url, message.id, carol.publicKey);

      await a.chat.sendOpenly(sent, a.chat.relaysAskingWho(sent));
      DeliveryState? state() => a.chat.deliveries.of(sent.id)[carol.publicKey];
      await until(
        () =>
            state() == DeliveryState.failed &&
            authenticatedOn(hers).contains(alice.publicKey),
      );
      expect(a.chat.deliveries.answersOf(sent.id, carol.publicKey), {
        hers.url: 'blocked: only people they trust',
      });
      expect(a.chat.relaysAskingWho(sent), isEmpty);
      expect(knowsWhoWrote(sent), isTrue);
      expect(a.chat.relaysAskingWho(before), isEmpty);
      expect(knowsWhoWrote(before), isFalse);
    });

    test(
      'a relay that left the list of someone hears of the user no more',
      () async {
        final next = MockRelay();
        addTearDown(next.stop);
        await hers.start();
        await next.start();
        takeWrapsFrom(hers, {alice.publicKey});
        await carolListsHerRelay();
        final a = await open(identity: alice, dataKeys: [aliceData]);
        await a.chat.send({carol.publicKey}, 'hello');
        final sent = a.chat.conversations.single.last!;
        await until(() => a.chat.relaysAskingWho(sent).isNotEmpty);
        await a.chat.sendOpenly(sent, a.chat.relaysAskingWho(sent));
        await until(() => a.chat.hasArrived(sent));

        await Future<void>.delayed(const Duration(seconds: 1));
        for (final list in await relayListsOf(next, carol)) {
          relay.publish(list);
        }
        await a.chat.findMessageRelays({carol.publicKey}, refresh: true);
        await a.chat.send({carol.publicKey}, 'you moved');
        final last = named(a.chat.conversations.single, 'you moved');
        await until(() => a.chat.hasArrived(last));
        expect(wrapsFor(next, carol.publicKey), hasLength(1));
        expect(wrapsFor(hers, carol.publicKey), hasLength(1));
      },
    );

    test('a relay that wants proof of work takes the messages', () async {
      await hers.start();
      askForWork(hers, kWrapWork);
      await carolListsHerRelay();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        wrapWork: kWrapWork,
      );
      await a.chat.send({carol.publicKey}, 'hello');
      final sent = a.chat.conversations.single.last!;
      await until(() => a.chat.hasArrived(sent));

      final c = await open(
        identity: carol,
        dataKeys: [_factory.createWithNewKeyPair()],
      );
      await until(() => c.chat.conversations.isNotEmpty);
      expect(contentsOf(c), ['hello']);
    });

    test('a message refused for want of work gets it when it is sent again, '
        'and the identity is not asked', () async {
      await hers.start();
      askForWork(hers, kWrapWork);
      await carolListsHerRelay();
      final store = newStore();
      final outgoing = newStore();
      // as before iolite did any
      final first = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
        outgoing: outgoing,
      );
      await first.chat.send({carol.publicKey}, 'hello');
      final sent = first.chat.conversations.single.last!;
      await until(
        () =>
            first.chat.deliveries.of(sent.id)[carol.publicKey] ==
            DeliveryState.failed,
      );
      final wrapId = first.chat.deliveries.wrapOf(sent.id, carol.publicKey)!;
      final refused = (await first.queue.get(
        wrapId,
        account: alice.publicKey,
      ))!.event;
      devices.remove(first);
      await first.close();

      final identity = MoodySigner(alice);
      final second = await open(
        identity: identity,
        dataKeys: [aliceData],
        store: store,
        outgoing: outgoing,
        wrapWork: kWrapWork,
      );
      final asked = identity.asked;
      await second.chat.sendAgain(sent);
      await until(() => second.chat.hasArrived(sent));
      expect(identity.asked, asked);
      final wrap = wrapsFor(hers, carol.publicKey).single;
      expect(wrap.id, isNot(refused.id));
      expect(wrap.pubkey, refused.pubkey);
      expect(wrap.content, refused.content);
      expect(await second.queue.get(wrapId, account: alice.publicKey), isNull);
    });

    test('a message whose key is gone is wrapped again', () async {
      await hers.start();
      hers.rejectEventsWith = 'blocked: not today';
      await carolListsHerRelay();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      a.chat.setDisappearAfter(
        a.chat.conversationWith({carol.publicKey}).id,
        const Duration(days: 1).inSeconds,
      );
      await a.chat.send({carol.publicKey}, 'hello');
      final sent = a.chat.conversationWith({carol.publicKey}).last!;
      Map<String, DeliveryState> missed() => a.chat.deliveries.of(sent.id);
      await until(() => missed()[carol.publicKey] == DeliveryState.failed);
      final wrapId = a.chat.deliveries.wrapOf(sent.id, carol.publicKey);

      hers
        ..rejectEventsWith = null
        ..requireAuthForEvents = true;
      await a.chat.sendAgain(sent);
      await until(() => missed().isEmpty);
      expect(wrapsFor(hers, carol.publicKey).single.id, isNot(wrapId));
      expect(await a.queue.get(wrapId!, account: alice.publicKey), isNull);
    });

    test('a message waits for a relay that does not answer', () async {
      await carolListsHerRelay();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({carol.publicKey}, 'hello');
      final sent = a.chat.conversations.single.last!;
      Map<String, DeliveryState> missed() => a.chat.deliveries.of(sent.id);
      expect(missed(), {carol.publicKey: DeliveryState.sending});
      await until(() => missed()[carol.publicKey] == DeliveryState.waiting);

      await hers.start();
      await a.chat.sendAgain(sent);
      await until(() => missed().isEmpty);
      expect(wrapsFor(hers, carol.publicKey), hasLength(1));
    });

    group('to a relay that is gone', () {
      late MockRelay picked;
      late int listedAt;

      Future<void> carolPicks(MockRelay hers) async => relay.publish(
        await carol.sign(
          Nip01Event(
            pubkey: carol.publicKey,
            kind: 10050,
            tags: [
              ['relay', hers.url],
            ],
            content: '',
            createdAt: listedAt++,
          ),
        ),
      );

      setUp(() async {
        listedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        picked = MockRelay();
        await picked.start();
        await carolPicks(hers);
      });

      tearDown(() => picked.stop());

      Future<ChatMessage> sendInVain(Device device) async {
        await device.chat.send({carol.publicKey}, 'hello');
        final sent = device.chat.conversations.single.last!;
        await until(
          () => mapEquals(
            device.chat.deliveries.answersOf(sent.id, carol.publicKey),
            {hers.url: null},
          ),
        );
        return sent;
      }

      test('a message leaves for the one its recipient picks, as it was, and '
          'the identity is not asked', () async {
        final identity = MoodySigner(alice);
        final a = await open(
          identity: identity,
          dataKeys: [aliceData],
          retriesQuickly: true,
        );
        final sent = await sendInVain(a);
        final wrapId = a.chat.deliveries.wrapOf(sent.id, carol.publicKey);
        final asked = identity.asked;

        await carolPicks(picked);
        await until(() => a.chat.hasArrived(sent));
        expect(wrapsFor(picked, carol.publicKey).single.id, wrapId);
        expect(identity.asked, asked);
      });

      test('a message leaves at the next launch for the one picked '
          'meanwhile', () async {
        final store = newStore();
        final outgoing = newStore();
        final first = await open(
          identity: alice,
          dataKeys: [aliceData],
          store: store,
          outgoing: outgoing,
          retriesQuickly: true,
        );
        final sent = await sendInVain(first);
        devices.remove(first);
        await first.close();

        await carolPicks(picked);
        final second = await open(
          identity: alice,
          dataKeys: [aliceData],
          store: store,
          outgoing: outgoing,
          retriesQuickly: true,
        );
        await until(() => second.chat.hasArrived(sent));
        expect(wrapsFor(picked, carol.publicKey), hasLength(1));
      });

      test('a deleted message leaves for no other', () async {
        final a = await open(
          identity: alice,
          dataKeys: [aliceData],
          retriesQuickly: true,
        );
        final sent = await sendInVain(a);
        final wrapId = a.chat.deliveries.wrapOf(sent.id, carol.publicKey);
        await a.chat.deleteMessage(sent);
        await carolPicks(picked);
        await a.chat.findMessageRelays({carol.publicKey}, refresh: true);
        await Future<void>.delayed(quickDelays.newRelays * 3);
        expect(
          wrapsFor(picked, carol.publicKey).map((wrap) => wrap.id),
          isNot(contains(wrapId)),
        );
      });
    });

    test('someone stays reachable while no relay tells', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      relay.answerRequests = false;
      await a.chat.findMessageRelays({carol.publicKey});
      expect(
        a.chat.canReach(a.chat.conversationWith({carol.publicKey})),
        isTrue,
      );
    });

    test('a message that was not sent says so at the next launch, and is '
        'wrapped again once the queue dropped it', () async {
      await hers.start();
      final store = SqliteLocalStore.inMemory();
      final first = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      await first.chat.send({carol.publicKey}, 'hello');
      await first.chat.send({bob.publicKey}, 'hello bob');
      await until(() => wrapsFor(relay, bob.publicKey).isNotEmpty);
      final toBob = first.chat.conversationWith({bob.publicKey}).last!;
      await until(() => first.chat.hasArrived(toBob));
      devices.remove(first);
      await first.close();

      // its queue is a new one, empty
      final second = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      final sent = second.chat
          .conversationWith({carol.publicKey})
          .messages
          .single;
      Map<String, DeliveryState> missed() => second.chat.deliveries.of(sent.id);
      await until(() => missed()[carol.publicKey] == DeliveryState.failed);

      await carolListsHerRelay();
      await second.chat.sendAgain(sent);
      await until(() => missed().isEmpty);
      expect(wrapsFor(hers, carol.publicKey), hasLength(1));
      expect(second.chat.hasArrived(sent), isTrue);

      final c = await open(
        identity: carol,
        dataKeys: [_factory.createWithNewKeyPair()],
      );
      await until(() => c.chat.conversations.isNotEmpty);
      expect(c.chat.conversations.single.last!.id, sent.id);
    });

    test('a message says that it arrived, still at the next launch for the '
        'last one', () async {
      final store = SqliteLocalStore.inMemory();
      final first = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      await first.chat.send({bob.publicKey}, 'one');
      final one = first.chat.conversations.single.last!;
      expect(first.chat.hasArrived(one), isFalse);
      await until(() => first.chat.hasArrived(one));
      await first.chat.send({bob.publicKey}, 'two');
      final two = first.chat.conversations.single.last!;
      await until(() => first.chat.hasArrived(two));
      await until(
        () async => (await store.readAll(Tables.deliveries))[two.id] == '{}',
      );
      devices.remove(first);
      await first.close();

      final second = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      expect(second.chat.hasArrived(two), isTrue);
      expect(second.chat.hasArrived(one), isFalse);
      expect((await store.readAll(Tables.deliveries)).keys, [two.id]);
    });

    test('a message that missed someone of a group did not arrive', () async {
      final a = await open(identity: alice, dataKeys: [aliceData]);
      await a.chat.send({bob.publicKey, carol.publicKey}, 'hello both');
      final sent = a.chat.conversations.single.last!;
      await until(
        () => mapEquals(a.chat.deliveries.of(sent.id), {
          carol.publicKey: DeliveryState.failed,
        }),
      );
      expect(a.chat.hasArrived(sent), isFalse);
    });

    test('a note is saved once a data relay has a copy, still at the next '
        'launch for the last one', () async {
      final store = newStore();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [],
        store: store,
      );
      await a.chat.send({alice.publicKey}, 'milk');
      await a.chat.send({alice.publicKey}, 'bread');
      final [milk, bread] = a.chat.conversations.single.messages;
      Set<DeliveryState> stateOf(ChatMessage note) =>
          a.chat.deliveriesOf(note.id).values.toSet();
      await until(() => stateOf(bread).single == DeliveryState.failed);
      expect(a.chat.hasArrived(bread), isFalse);

      a.chat.setDataRelays([relay.url]);
      await until(() => a.chat.hasArrived(milk) && a.chat.hasArrived(bread));
      expect(wrapsFor(relay, alice.publicKey), isEmpty);
      await until(
        () async => (await store.readAll(Tables.deliveries))[bread.id] == '{}',
      );
      await devices.removeLast().close();

      final again = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      expect(again.chat.hasArrived(bread), isTrue);
      expect((await store.readAll(Tables.deliveries)).keys, [bread.id]);
    });

    test('a note that waits when the app closes is still followed', () async {
      final store = newStore();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [],
        store: store,
      );
      await a.chat.send({alice.publicKey}, 'milk');
      final note = a.chat.conversations.single.last!;
      await devices.removeLast().close();

      final again = await open(
        identity: alice,
        dataKeys: [aliceData],
        dataRelays: [],
        store: store,
      );
      expect(again.chat.deliveriesOf(note.id), hasLength(1));
      again.chat.setDataRelays([relay.url]);
      await until(() => again.chat.hasArrived(note));
    });

    test('one copy of a note is enough', () async {
      final other = _factory.createWithNewKeyPair();
      final a = await open(identity: alice, dataKeys: [aliceData, other]);
      relay.onMessage = (client, message) =>
          message.first == 'EVENT' &&
          (message[1] as Map)['pubkey'] == other.publicKey;
      await a.chat.send({alice.publicKey}, 'milk');
      final note = a.chat.conversations.single.last!;
      await until(() => a.chat.hasArrived(note));
      expect(dataOf(relay, other.publicKey), isEmpty);
    });

    test('a deleted message is not followed any more', () async {
      final store = SqliteLocalStore.inMemory();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      await a.chat.send({carol.publicKey}, 'hello');
      final sent = a.chat.conversations.single.last!;
      await until(
        () =>
            a.chat.deliveries.of(sent.id)[carol.publicKey] ==
            DeliveryState.failed,
      );
      await a.chat.deleteMessage(sent);
      expect(a.chat.deliveries.of(sent.id), isEmpty);
      expect(await store.readAll(Tables.deliveries), isEmpty);
    });
  });

  group('without a network at launch', () {
    Future<void> writesTo(NostrSigner recipient) async {
      final wrap =
          await GiftWrap(
            signer: () => bob,
            eventVerifier: Bip340EventVerifier(),
            signerFactory: _factory,
          ).toGiftWrap(
            rumor: Nip01Event(
              pubkey: bob.publicKey,
              kind: kChatMessageKind,
              tags: [
                ['p', recipient.publicKey],
              ],
              content: 'are you there?',
            ),
            recipientPubkey: recipient.publicKey,
          );
      relay.publish(wrap);
    }

    test('what comes is received once it is back', () async {
      await relay.stop();
      final a = await open(identity: alice, dataKeys: [aliceData]);
      expect(a.chat.identityRelays, isEmpty);
      await relay.start();
      await writesTo(alice);
      a.chat.reconnect();
      await until(() => contentsOf(a).length == 1);
      expect(a.chat.hasDmRelays, isTrue);
    });

    test('the message relays of the last launch are used', () async {
      final store = newStore();
      final a = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      expect(a.chat.identityRelays, [relay.url]);
      await a.close();
      devices.remove(a);

      await relay.stop();
      final again = await open(
        identity: alice,
        dataKeys: [aliceData],
        store: store,
      );
      expect(again.chat.identityRelays, [relay.url]);
      await relay.start();
      await writesTo(alice);
      await until(() => contentsOf(again).length == 1);
    });
  });
}
