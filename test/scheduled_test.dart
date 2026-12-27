import 'dart:async';
import 'dart:convert';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/chat/chat_store.dart';
import 'package:iolite/src/chat/deliveries.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/chat/scheduled.dart';
import 'package:iolite/src/chat/scheduler_client.dart';
import 'package:iolite/src/data_keys/data_events.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

import 'fake_blossom.dart';
import 'fake_scheduler.dart';
import 'local_chat.dart';
import 'local_files.dart';

const _factory = Bip340SignerFactory();
const _server = 'https://one.blossom.test';

Future<void> _until(FutureOr<bool> Function() condition) async {
  final waited = Stopwatch()..start();
  while (!await condition()) {
    if (waited.elapsed > const Duration(seconds: 15)) {
      fail('condition not met after 15 seconds');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  late MockRelay relay;
  late FakeScheduler scheduler;
  late FakeBlossom blossom;
  late NostrSigner alice, aliceData, bob, carol;

  /// Who does not say where they receive messages.
  late NostrSigner dave;
  final closes = <Future<void> Function()>[];
  final stores = <LocalStore>[];

  LocalStore newStore() {
    final store = SqliteLocalStore.inMemory();
    stores.add(store);
    return store;
  }

  Future<ChatService> open(
    NostrSigner identity, {
    NostrSigner? dataKey,
    LocalStore? store,
    String? fileServer,
  }) async {
    final (chat, close) = await openChat(
      relay,
      blossom: blossom,
      identity: identity,
      dataKey: dataKey,
      store: store,
      scheduler: scheduler.address,
      fileServer: fileServer,
    );
    closes.add(close);
    await chat.start();
    return chat;
  }

  /// Alice's, on one more device when called again.
  Future<ChatService> openAlice({LocalStore? store}) => open(
    alice,
    dataKey: _factory.create((aliceData as Bip340Signer).privateKey!),
    store: store,
  );

  Future<Nip01Event> messageRelays(NostrSigner user, List<String> relays) =>
      user.sign(
        Nip01Event(
          pubkey: user.publicKey,
          kind: 10050,
          tags: [
            for (final relay in relays) ['relay', relay],
          ],
          content: '',
        ),
      );

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    alice = _factory.createWithNewKeyPair();
    aliceData = _factory.createWithNewKeyPair();
    bob = _factory.createWithNewKeyPair();
    carol = _factory.createWithNewKeyPair();
    dave = _factory.createWithNewKeyPair();
    relay = MockRelay();
    await relay.start(
      events: [
        await messageRelays(alice, [relay.url]),
        await messageRelays(bob, [relay.url]),
        await messageRelays(carol, [relay.url]),
      ],
    );
    blossom = FakeBlossom([_server]);
    scheduler = FakeScheduler(relay);
    await scheduler.start();
  });

  tearDown(() async {
    for (final close in closes) {
      await close();
    }
    closes.clear();
    for (final store in stores) {
      await store.close();
    }
    stores.clear();
    await scheduler.stop();
    await relay.stop();
  });

  DateTime inSeconds(int seconds) =>
      DateTime.now().add(Duration(seconds: seconds));
  DateTime tomorrow() => DateTime.now().add(const Duration(days: 1));

  List<String> contentsOf(ChatService chat) => [
    for (final conversation in chat.conversations)
      for (final message in conversation.messages) message.content,
  ];

  List<Nip01Event> wrapsFor(String pubkey) => relay.matchingEvents(
    Filter(kinds: [GiftWrap.kGiftWrapEventKind], pTags: [pubkey]),
  );

  List<Nip01Event> recordsOf(NostrSigner dataKey) => relay.matchingEvents(
    Filter(kinds: [kDataRecordKind], authors: [dataKey.publicKey]),
  );

  Conversation withBob(ChatService chat) =>
      chat.conversationWith({bob.publicKey});

  test('goes out at its time, and not before', () async {
    final a = await openAlice();
    final b = await open(bob);
    final at = inSeconds(4);
    await a.schedule({bob.publicKey}, 'happy birthday', at: at);

    final waiting = a.scheduledIn(withBob(a)).single;
    expect(waiting.message.content, 'happy birthday');
    expect(waiting.at, at.millisecondsSinceEpoch ~/ 1000);
    expect(a.conversations, [withBob(a)]);
    expect(a.isAccepted(withBob(a)), isTrue);
    expect(contentsOf(a), isEmpty);
    expect(wrapsFor(bob.publicKey), isEmpty);

    await _until(() => contentsOf(b).isNotEmpty);
    expect(
      DateTime.now().isBefore(at.subtract(const Duration(seconds: 1))),
      isFalse,
    );
    final received = b.conversations.single.last!;
    expect(received.content, 'happy birthday');
    expect(received.sender, alice.publicKey);
    expect(received.createdAt, waiting.at);

    await _until(() => contentsOf(a).isNotEmpty);
    expect(a.scheduledIn(withBob(a)), isEmpty);
    expect(a.conversations.single.last!.id, received.id);
    expect(a.conversations.single.headers.last.followsNothing, isTrue);
    await _until(() => a.deliveriesOf(received.id).isEmpty);
    await _until(() => !a.scheduled.has(received.id));
  });

  test('the scheduler learns neither who writes nor what', () async {
    final a = await openAlice();
    await a.schedule({bob.publicKey, carol.publicKey}, 'later', at: tomorrow());
    await _until(() => scheduler.jobs.length == 2);
    final requesters = {for (final job in scheduler.jobs) job.request.pubkey};
    expect(requesters, hasLength(2));
    expect(requesters, isNot(contains(alice.publicKey)));
    expect(requesters, isNot(contains(aliceData.publicKey)));
    for (final FakeJob(:event, :payload) in scheduler.jobs) {
      expect(event.kind, GiftWrap.kGiftWrapEventKind);
      expect(event.hasValidId, isTrue);
      expect(event.createdAt, lessThan(payload['schedule_at']! as int));
      expect(payload['relays'], [relay.url]);
      expect(jsonEncode(payload), isNot(contains(alice.publicKey)));
    }
  });

  test('a relay of a private network is left out', () async {
    relay.publish(
      await messageRelays(dave, [
        'ws://127.0.0.1:4869',
        'ws://192.168.1.12',
        'wss://relay.example.com',
        'ws://[::1]:7777',
      ]),
    );
    final a = await openAlice();
    await a.schedule({dave.publicKey}, 'later', at: tomorrow());
    await _until(() => scheduler.jobs.isNotEmpty);
    expect(scheduler.jobs.single.relays, ['wss://relay.example.com']);
  });

  test('another device sees it and takes it back', () async {
    final first = await openAlice();
    await first.schedule({bob.publicKey}, 'never mind', at: tomorrow());
    await _until(() => recordsOf(aliceData).isNotEmpty);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    expect(recordsOf(aliceData).single.createdAt, lessThan(now));

    // the identity of this device refuses every request
    final second = await open(
      _factory.readOnly(alice.publicKey),
      dataKey: _factory.create((aliceData as Bip340Signer).privateKey!),
    );
    await _until(() => second.scheduledIn(withBob(second)).isNotEmpty);
    final entry = second.scheduledIn(withBob(second)).single;
    expect(entry.message.content, 'never mind');
    expect(contentsOf(second), isEmpty);

    expect(await second.scheduled.withdraw(entry.id), isTrue);
    expect(scheduler.jobs.single.status, 'cancelled');
    expect(second.scheduledIn(withBob(second)), isEmpty);
    await _until(() => first.scheduledIn(withBob(first)).isEmpty);
    expect(first.conversations, isEmpty);

    // the record is deleted, and a removal says why
    await _until(() => recordsOf(aliceData).length == 1);
    final third = await openAlice();
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(third.scheduledIn(withBob(third)), isEmpty);
    expect(third.conversations, isEmpty);
  });

  test('a scheduler that refuses leaves nothing behind', () async {
    scheduler.relay.rejectEventsWith = 'blocked: no more than 3 jobs';
    final store = newStore();
    final a = await openAlice(store: store);
    await expectLater(
      a.schedule({bob.publicKey}, 'later', at: tomorrow()),
      throwsA(
        isA<ScheduleException>()
            .having((e) => e.problem, 'problem', ScheduleProblem.refused)
            .having((e) => e.details, 'details', contains('no more than 3')),
      ),
    );
    expect(a.scheduledIn(withBob(a)), isEmpty);
    expect(a.conversations, isEmpty);
    expect(await ChatStore(store).scheduled(), isEmpty);
    expect(recordsOf(aliceData), isEmpty);
  });

  test('all the members of a group are written to, or none', () async {
    var asked = 0;
    scheduler.relay.onMessage = (client, message) {
      if (message case ['EVENT', {'kind': kScheduleRequestKind, 'id': final id}]
          when ++asked == 2) {
        client.send(['OK', id, false, 'rate-limited: slow down']);
        return true;
      }
      return false;
    };
    final a = await openAlice();
    await expectLater(
      a.schedule({bob.publicKey, carol.publicKey}, 'both', at: tomorrow()),
      throwsA(isA<ScheduleException>()),
    );
    await _until(() => scheduler.jobs.singleOrNull?.status == 'cancelled');
    expect(a.conversations, isEmpty);
  });

  test('nothing is scheduled without the scheduler', () async {
    await scheduler.relay.stop();
    final a = await openAlice();
    await expectLater(
      a.schedule({bob.publicKey}, 'later', at: tomorrow()),
      throwsA(
        isA<ScheduleException>().having(
          (e) => e.problem,
          'problem',
          ScheduleProblem.unreachable,
        ),
      ),
    );
    expect(a.conversations, isEmpty);
  });

  test('nothing is scheduled for who does not say where they '
      'receive messages', () async {
    final a = await openAlice();
    await expectLater(
      a.schedule({dave.publicKey}, 'later', at: tomorrow()),
      throwsA(
        isA<ScheduleException>().having(
          (e) => e.problem,
          'problem',
          ScheduleProblem.recipientNotFound,
        ),
      ),
    );
    expect(scheduler.jobs, isEmpty);
  });

  test('goes to the relays someone reads, without message relays', () async {
    relay.publish(
      await dave.sign(
        Nip01Event(
          pubkey: dave.publicKey,
          kind: 10002,
          tags: [
            ['r', 'wss://relay.example.com', 'read'],
            ['r', relay.url, 'write'],
          ],
          content: '',
        ),
      ),
    );
    final a = await openAlice();
    await a.schedule({dave.publicKey}, 'later', at: tomorrow());
    await _until(() => scheduler.jobs.isNotEmpty);
    expect(scheduler.jobs.single.relays, ['wss://relay.example.com']);
  });

  test('a member of a group without message relays is shown as missed once '
      'it is out', () async {
    final a = await openAlice();
    final at = inSeconds(2);
    await a.schedule({bob.publicKey, dave.publicKey}, 'both', at: at);
    final id = a.scheduled.waiting.single.id;
    expect(a.deliveriesOf(id), isEmpty);
    await _until(() => contentsOf(a).isNotEmpty);
    await _until(() => a.deliveriesOf(id).length == 1);
    expect(a.deliveriesOf(id), {dave.publicKey: DeliveryState.failed});
    expect(a.hasArrived(a.conversations.single.last!), isFalse);
  });

  test('taken back too late, it is among the messages', () async {
    final a = await openAlice();
    await a.schedule({bob.publicKey}, 'gone', at: tomorrow());
    await _until(() => scheduler.jobs.isNotEmpty);
    scheduler.isMute = true;
    await scheduler.publish(scheduler.jobs.single);
    scheduler.isMute = false;

    final id = a.scheduled.waiting.single.id;
    expect(await a.scheduled.withdraw(id), isFalse);
    await _until(() => contentsOf(a).isNotEmpty);
    expect(contentsOf(a), ['gone']);
    expect(a.deliveriesOf(id), isEmpty);
  });

  test('it is sent again when the scheduler could not', () async {
    final a = await openAlice();
    final b = await open(bob);
    scheduler.isStuck = true;
    await a.schedule({bob.publicKey}, 'finally', at: inSeconds(2));
    await _until(() => contentsOf(a).isNotEmpty);
    final message = a.conversations.single.last!;
    expect(a.deliveriesOf(message.id), {bob.publicKey: DeliveryState.sending});
    await scheduler.tell(scheduler.jobs.single, 'failed', 'no relay took it');
    await _until(
      () => a.deliveriesOf(message.id)[bob.publicKey] == DeliveryState.failed,
    );
    expect(contentsOf(b), isEmpty);

    await a.sendAgain(message);
    await _until(() => contentsOf(b).isNotEmpty);
    expect(b.conversations.single.last!.id, message.id);
    await _until(() => a.deliveriesOf(message.id).isEmpty);
    expect(a.scheduled.has(message.id), isFalse);
  });

  test('tells before its time that it will not go out', () async {
    final a = await openAlice();
    await a.schedule({bob.publicKey}, 'later', at: tomorrow());
    await _until(() => scheduler.jobs.isNotEmpty);
    expect(a.scheduled.waiting.single.refusal, isNull);
    await scheduler.tell(scheduler.jobs.single, 'cancelled', 'by the operator');
    await _until(() => a.scheduled.waiting.single.refusal != null);
    expect(a.scheduled.waiting.single.refusal, 'by the operator');
    expect(await a.scheduled.withdraw(a.scheduled.waiting.single.id), isTrue);
    expect(a.conversations, isEmpty);
  });

  test('a note to oneself needs no scheduler', () async {
    await scheduler.relay.stop();
    final first = await openAlice();
    final second = await openAlice();
    await first.schedule({alice.publicKey}, 'call back', at: inSeconds(3));
    await _until(() => second.scheduled.waiting.isNotEmpty);
    expect(contentsOf(second), isEmpty);
    await _until(() => contentsOf(first).isNotEmpty);
    await _until(() => contentsOf(second).isNotEmpty);
    expect(scheduler.jobs, isEmpty);
    expect(wrapsFor(alice.publicKey), isEmpty);
    expect(first.hasArrived(first.conversations.single.last!), isTrue);

    await first.schedule({alice.publicKey}, 'not this one', at: tomorrow());
    final id = first.scheduled.waiting.single.id;
    expect(await first.scheduled.withdraw(id), isTrue);
    expect(first.scheduled.waiting, isEmpty);
  });

  test('a note to oneself that waited is saved, though the app was closed '
      'meanwhile', () async {
    final store = newStore();
    final a = await openAlice(store: store);
    await a.schedule({alice.publicKey}, 'call back', at: inSeconds(3));
    final note = a.scheduled.waiting.single.message;
    await _until(() => a.hasArrived(note));
    await _until(
      () async => (await store.readAll(Tables.deliveries))[note.id] == '{}',
    );
    await closes.removeLast()();

    final again = await openAlice(store: store);
    await _until(() => contentsOf(again).isNotEmpty);
    expect(again.hasArrived(note), isTrue);
  });

  test('the timer of the conversation counts from its time', () async {
    final a = await openAlice();
    a.setDisappearAfter(withBob(a).id, 3600);
    final at = tomorrow();
    await a.schedule({bob.publicKey}, 'short lived', at: at);
    await _until(() => scheduler.jobs.isNotEmpty);
    final expiresAt = at.millisecondsSinceEpoch ~/ 1000 + 3600;
    expect(a.scheduled.waiting.single.message.expiresAt, expiresAt);
    expect(scheduler.jobs.single.event.getFirstTag('expiration'), '$expiresAt');
  });

  test('goes out while the app is closed', () async {
    final store = newStore();
    final b = await open(bob);
    final a = await openAlice(store: store);
    await a.schedule({bob.publicKey}, 'asleep', at: inSeconds(3));
    final id = a.scheduled.waiting.single.id;
    await closes.removeLast()();

    await _until(() => contentsOf(b).isNotEmpty);
    final again = await openAlice(store: store);
    expect(contentsOf(again), ['asleep']);
    await _until(() => !again.scheduled.has(id));
    expect(again.deliveriesOf(id), isEmpty);
    expect(again.hasArrived(again.conversations.single.last!), isTrue);
    expect(await ChatStore(store).scheduled(), isEmpty);
  });

  test('still waits after the app was closed', () async {
    final store = newStore();
    final a = await openAlice(store: store);
    await a.schedule({bob.publicKey}, 'later', at: tomorrow());
    await closes.removeLast()();

    final again = await openAlice(store: store);
    expect(again.conversations, [withBob(again)]);
    final id = again.scheduledIn(withBob(again)).single.id;
    expect(await again.scheduled.withdraw(id), isTrue);
    expect(scheduler.jobs.single.status, 'cancelled');
  });

  test('what was cut off halfway is called off', () async {
    final store = newStore();
    final a = await openAlice(store: store);
    await a.schedule({bob.publicKey}, 'half', at: tomorrow());
    await _until(() => scheduler.jobs.isNotEmpty);
    final entry = a.scheduled.waiting.single;
    await closes.removeLast()();
    await ChatStore(store).putScheduled(entry..isLeft = false);

    final again = await openAlice(store: store);
    expect(again.scheduled.waiting, isEmpty);
    await _until(() => scheduler.jobs.single.status == 'cancelled');
    expect(await ChatStore(store).scheduled(), isEmpty);
  });

  test('goes with its conversation, and with a blocked account', () async {
    final a = await openAlice();
    await a.schedule({bob.publicKey}, 'one', at: tomorrow());
    await a.schedule({carol.publicKey}, 'two', at: tomorrow());
    await _until(() => scheduler.jobs.length == 2);
    await a.removeConversation(withBob(a));
    a.setBlocked(carol.publicKey, true);
    expect(a.conversations, isEmpty);
    await _until(
      () => scheduler.jobs.every((job) => job.status == 'cancelled'),
    );
    await _until(() => a.scheduled.waiting.isEmpty);
  });

  test('an account that is deleted takes everything back', () async {
    final a = await openAlice();
    await a.schedule({bob.publicKey}, 'later', at: tomorrow());
    await _until(() => scheduler.jobs.isNotEmpty);
    await scheduler.relay.stop();
    await a.scheduled.withdrawAll();
    await a.queue.clearLocalAccountData(account: alice.publicKey);
    expect(await a.queue.listAll(), hasLength(1));
    await scheduler.relay.start();
    await _until(() => scheduler.jobs.single.status == 'cancelled');
  });

  test('a new data key gets what still waits', () async {
    final a = await openAlice();
    await a.schedule({bob.publicKey}, 'later', at: tomorrow());
    final next = _factory.createWithNewKeyPair();
    await a.copyTo(next);
    await _until(() => recordsOf(next).isNotEmpty);

    final other = await open(alice, dataKey: next);
    await _until(() => other.scheduled.waiting.isNotEmpty);
    final id = other.scheduled.waiting.single.id;
    expect(await other.scheduled.withdraw(id), isTrue);
    expect(scheduler.jobs.single.status, 'cancelled');
  });

  test('a message deleted for all is not sent afterwards', () async {
    final a = await openAlice();
    final b = await open(bob);
    scheduler.isStuck = true;
    await a.schedule({bob.publicKey}, 'oops', at: inSeconds(2));
    await _until(() => contentsOf(a).isNotEmpty);
    await a.deleteMessage(a.conversations.single.last!);
    expect(contentsOf(a), isEmpty);
    await _until(() => scheduler.jobs.single.status == 'cancelled');
    expect(contentsOf(b), isEmpty);
  });

  group('a file', () {
    final bytes = Uint8List.fromList(List.generate(2000, (i) => i % 251));

    Future<void> schedule(ChatService chat, DateTime at) => chat.scheduleBytes(
      {bob.publicKey},
      bytes,
      mimeType: 'image/png',
      width: 4,
      height: 3,
      at: at,
    );

    test('goes out at its time, and is uploaded before', () async {
      final a = await openAlice();
      final b = await open(bob);
      await schedule(a, inSeconds(3));
      expect(blossom.blobs[_server], hasLength(1));
      expect(a.pendingFilesOf(withBob(a)), isEmpty);
      final file = a.scheduledIn(withBob(a)).single.message.file!;
      expect((file.mimeType, file.width, file.height), ('image/png', 4, 3));
      expect(contentsOf(b), isEmpty);

      await _until(() => contentsOf(b).isNotEmpty);
      final received = b.conversations.single.last!;
      expect(await b.openBytes(received), bytes);
      await _until(() => contentsOf(a).isNotEmpty);
      expect(await a.openedBytes(a.conversations.single.last!), bytes);
    });

    test('skips the server of iolite, which may forget it before', () async {
      const ofIolite = 'https://iolite.test';
      blossom = FakeBlossom([_server, ofIolite]);
      final a = await open(
        alice,
        dataKey: _factory.create((aliceData as Bip340Signer).privateKey!),
        fileServer: ofIolite,
      );
      await schedule(a, tomorrow());
      expect(blossom.blobs[ofIolite], isEmpty);
      expect(blossom.blobs[_server], hasLength(1));
    });

    test('leaves its servers when it is taken back', () async {
      final a = await openAlice();
      await schedule(a, tomorrow());
      final entry = a.scheduled.waiting.single;

      // another device can read it before
      final other = await openAlice();
      await _until(() => other.scheduled.waiting.isNotEmpty);
      final message = other.scheduled.waiting.single.message;
      expect(await other.openBytes(message), bytes);

      expect(await other.scheduled.withdraw(entry.id), isTrue);
      await _until(() => blossom.blobs[_server]!.isEmpty);
      await _until(() => a.openedFile(entry.message) == null);
    });

    test('leaves its servers when the scheduler refuses it', () async {
      scheduler.refusal = 'no room left';
      final a = await openAlice();
      await expectLater(
        schedule(a, tomorrow()),
        throwsA(
          isA<ScheduleException>().having(
            (e) => e.details,
            'details',
            contains('no room left'),
          ),
        ),
      );
      await _until(() => blossom.blobs[_server]!.isEmpty);
      expect(a.conversations, isEmpty);
    });

    test('is not scheduled when no server takes it', () async {
      blossom.isDown = true;
      final a = await openAlice();
      await expectLater(
        schedule(a, tomorrow()),
        throwsA(
          isA<ChatFileException>().having(
            (e) => e.problem,
            'problem',
            ChatFileProblem.notUploaded,
          ),
        ),
      );
      expect(scheduler.jobs, isEmpty);
      expect(a.pendingFilesOf(withBob(a)), isEmpty);
    });
  });

  group('another scheduler', () {
    late FakeScheduler other;

    setUp(() async {
      other = FakeScheduler(relay);
      await other.start();
    });

    tearDown(() => other.stop());

    test('is found, tried, then used on every device', () async {
      await other.announce(relay, 'Other');
      // a service that uses the same kind for something else
      relay.publish(
        await carol.sign(
          Nip01Event(
            pubkey: carol.publicKey,
            kind: 31990,
            tags: [
              ['d', 'audit'],
              ['k', '$kScheduleRequestKind'],
            ],
            content: jsonEncode({'name': 'Audit'}),
          ),
        ),
      );
      final a = await openAlice();
      expect(a.schedulers, [scheduler.address]);
      await a.schedule({bob.publicKey}, 'first', at: tomorrow());

      final found = (await a.schedulerDirectory.find()).single;
      expect(found.name, 'Other');
      expect(found.about, 'Sends events later');
      await a.addScheduler(found.pubkey, name: found.name);
      expect(a.schedulers, [scheduler.address, other.address]);
      expect(a.schedulerNameOf(other.address), 'Other');
      a.removeScheduler(scheduler.signer.publicKey);
      expect(a.schedulers, [other.address]);
      // one has to stay
      a.removeScheduler(other.signer.publicKey);
      expect(a.schedulers, [other.address]);

      // the try says nothing of the user, and is taken back
      await _until(() => other.jobs.single.status == 'cancelled');
      final tried = other.jobs.single;
      expect(jsonEncode(tried.payload), isNot(contains(alice.publicKey)));
      expect(
        int.parse(tried.event.getFirstTag('expiration')!),
        lessThan(tried.at),
      );

      final second = await openAlice();
      await _until(() => listEquals(second.schedulers, [other.address]));
      await second.schedule({bob.publicKey}, 'second', at: tomorrow());
      expect(other.jobs, hasLength(2));

      // the first one has kept what it was left
      expect(scheduler.jobs, hasLength(1));
      await _until(() => second.scheduled.waiting.length == 2);
      final first = second.scheduled.waiting.firstWhere(
        (entry) => entry.message.content == 'first',
      );
      expect(await second.scheduled.withdraw(first.id), isTrue);
      expect(scheduler.jobs.single.status, 'cancelled');

      await second.addScheduler(scheduler.signer.publicKey);
      second.removeScheduler(other.signer.publicKey);
      expect(second.schedulers, [scheduler.address]);
      await _until(() => listEquals(a.schedulers, [scheduler.address]));
    });

    test('is not used when only its relay answers', () async {
      await other.announce(relay, 'Other');
      other.isMute = true;
      final a = await openAlice();
      await expectLater(
        a.addScheduler(other.signer.publicKey),
        throwsA(
          isA<ScheduleException>().having(
            (e) => e.problem,
            'problem',
            ScheduleProblem.unreachable,
          ),
        ),
      );
      expect(a.schedulers, [scheduler.address]);
    });

    test('is not used when it refuses the try', () async {
      await other.announce(relay, 'Other');
      other.refusal = 'members only';
      final a = await openAlice();
      await expectLater(
        a.addScheduler(other.signer.publicKey),
        throwsA(
          isA<ScheduleException>()
              .having((e) => e.problem, 'problem', ScheduleProblem.refused)
              .having((e) => e.details, 'details', 'members only'),
        ),
      );
      expect(a.schedulers, [scheduler.address]);
    });

    test('is found by the relays of its address', () async {
      final a = await openAlice();
      await expectLater(
        a.addScheduler(other.signer.publicKey),
        throwsA(
          isA<ScheduleException>().having(
            (e) => e.problem,
            'problem',
            ScheduleProblem.schedulerNotFound,
          ),
        ),
      );
      await a.addScheduler(other.signer.publicKey, hints: [other.relay.url]);
      expect(a.schedulers, [scheduler.address, other.address]);
      expect(a.schedulerNameOf(other.address), '127.0.0.1');
    });
  });

  group('two schedulers', () {
    late FakeScheduler other;

    setUp(() async {
      other = FakeScheduler(relay);
      await other.start();
    });

    tearDown(() => other.stop());

    Future<ChatService> openBoth() async {
      final a = await openAlice();
      await a.addScheduler(other.signer.publicKey, hints: [other.relay.url]);
      await _until(() => other.jobs.single.status == 'cancelled');
      other.jobs.clear();
      return a;
    }

    test('have the same event, which arrives once', () async {
      final a = await openBoth();
      final b = await open(bob);
      final missing = await a.schedule(
        {bob.publicKey},
        'twice',
        at: inSeconds(3),
      );
      expect(missing, isEmpty);
      final [first, second] = [scheduler.jobs.single, other.jobs.single];
      expect(first.event.id, second.event.id);
      expect(first.request.pubkey, isNot(second.request.pubkey));
      expect(first.payload['job_id'], isNot(second.payload['job_id']));

      await _until(
        () => first.status == 'published' && second.status == 'published',
      );
      await _until(() => a.scheduled.waiting.isEmpty);
      await _until(() => contentsOf(b).isNotEmpty);
      expect(contentsOf(b), ['twice']);
      expect(contentsOf(a), ['twice']);
      final message = a.conversations.single.last!;
      await _until(() => a.deliveriesOf(message.id).isEmpty);
    });

    test('send it when one is down at that time', () async {
      final a = await openBoth();
      final b = await open(bob);
      await a.schedule({bob.publicKey}, 'anyway', at: inSeconds(3));
      await scheduler.stop();
      await _until(() => contentsOf(b).isNotEmpty);
      await _until(() => contentsOf(a).isNotEmpty);
      final message = a.conversations.single.last!;
      await _until(() => a.deliveriesOf(message.id).isEmpty);
    });

    test('send it when one gives up', () async {
      final a = await openBoth();
      await a.schedule({bob.publicKey}, 'anyway', at: tomorrow());
      final entry = a.scheduled.waiting.single;
      await scheduler.tell(scheduler.jobs.single, 'failed', 'shutting down');
      await _until(() => entry.holders.length == 1);
      expect(entry.refusal, isNull);
      await other.tell(other.jobs.single, 'failed', 'me too');
      await _until(() => entry.refusal != null);
      expect(entry.refusal, isNotEmpty);
    });

    test('one is enough to schedule, and the other is named', () async {
      final a = await openBoth();
      other.isMute = true;
      final waited = Stopwatch()..start();
      final missing = await a.schedule(
        {bob.publicKey},
        'with one',
        at: tomorrow(),
      );
      expect(waited.elapsed, lessThan(const Duration(seconds: 8)));
      expect(missing, [other.address]);
      // in case it was the answer that got lost
      await _until(() => other.jobs.single.status == 'cancelled');

      // no device waits for it to take the message back
      final second = await openAlice();
      await _until(() => second.scheduled.waiting.isNotEmpty);
      final entry = second.scheduled.waiting.single;
      expect(entry.holders, {scheduler.address});
      expect(await second.scheduled.withdraw(entry.id), isTrue);
    });

    test('one that refuses does not keep the other from it', () async {
      final a = await openBoth();
      other.refusal = 'no room left';
      final missing = await a.schedule(
        {bob.publicKey},
        'with one',
        at: tomorrow(),
      );
      expect(missing, [other.address]);
      expect(a.scheduled.waiting.single.refusal, isNull);
    });

    test('nothing is scheduled when none takes it', () async {
      final a = await openBoth();
      scheduler.isMute = true;
      other.refusal = 'no room left';
      await expectLater(
        a.schedule({bob.publicKey}, 'nowhere', at: tomorrow()),
        throwsA(
          isA<ScheduleException>()
              .having((e) => e.problem, 'problem', ScheduleProblem.refused)
              .having((e) => e.details, 'details', 'no room left'),
        ),
      );
      expect(a.scheduled.waiting, isEmpty);
      await _until(() => scheduler.jobs.single.status == 'cancelled');
    });

    test('both have to drop it when it is taken back', () async {
      final a = await openBoth();
      await a.schedule({bob.publicKey}, 'never mind', at: tomorrow());
      final entry = a.scheduled.waiting.single;
      other.isMute = true;
      bool? inTime;
      unawaited(a.scheduled.withdraw(entry.id).then((it) => inTime = it));
      await _until(() => scheduler.jobs.single.status == 'cancelled');
      await _until(() => entry.holders.length == 1);
      expect(entry.holders, {other.address});
      expect(entry.isWithdrawing, isTrue);
      expect(inTime, isNull);

      await _until(() => other.jobs.single.status == 'cancelled');
      other.isMute = false;
      await other.tell(other.jobs.single, 'cancelled');
      await _until(() => inTime != null);
      expect(inTime, isTrue);
      expect(a.scheduled.waiting, isEmpty);
    });

    test('it is too late once one sent it', () async {
      final a = await openBoth();
      final b = await open(bob);
      await a.schedule({bob.publicKey}, 'gone', at: tomorrow());
      final entry = a.scheduled.waiting.single;
      other.isMute = true;
      await other.publish(other.jobs.single);
      other.isMute = false;
      expect(await a.scheduled.withdraw(entry.id), isFalse);
      await _until(() => contentsOf(b).isNotEmpty);
      expect(contentsOf(a), ['gone']);
    });

    test('one that never answers is not waited for past a day', () async {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      for (final (days, isWaiting) in [(0, true), (2, false), (40, false)]) {
        final store = newStore();
        final rumor = Nip01Event(
          pubkey: alice.publicKey,
          kind: kChatMessageKind,
          createdAt: now - days * 86400 - 60,
          tags: [
            ['p', bob.publicKey],
          ],
          content: 'never mind',
        );
        await ChatStore(store).putScheduled(
          ScheduledMessage(
            ChatMessage.fromRumor(rumor),
            isLeft: true,
            isWithdrawing: true,
            jobs: [
              for (final (i, at) in [scheduler.address, other.address].indexed)
                ScheduledJob(
                  id: '$i' * 64,
                  recipient: bob.publicKey,
                  privateKey: _factory.generateKeyPair().privateKey,
                  requestId: '$i' * 64,
                  scheduler: at,
                )..status = i == 0 ? JobStatus.cancelled : JobStatus.scheduled,
            ],
          ),
        );
        final a = await openAlice(store: store);
        expect(a.scheduled.waiting, hasLength(isWaiting ? 1 : 0));
        expect(contentsOf(a), isEmpty);
      }
    });

    test('a third is the last one', () async {
      final a = await openBoth();
      for (var i = 0; i < 2; i++) {
        final more = FakeScheduler(relay);
        await more.start();
        await a.addScheduler(more.signer.publicKey, hints: [more.relay.url]);
        await more.stop();
      }
      expect(a.schedulers, hasLength(kMaxSchedulers));
    });
  });
}
