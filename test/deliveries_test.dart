import 'dart:async';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/deliveries.dart';
import 'package:iolite/src/chat/wrap_keys.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

const _refuses = RelayPublishOutcome.refused('pow: 28 bits needed');
const _isGone = RelayPublishOutcome.failed(
  RelayFailure(RelayFailureKind.unreachable, 'HTTP 410'),
);

void main() {
  final alice = const Bip340SignerFactory().createWithNewKeyPair();
  final one = RelayUrl.parse('wss://one.test');
  final two = RelayUrl.parse('wss://two.test');
  late Map<RelayUrl, RelayPublishOutcome> outcomes;

  /// Those of the relays that know who writes.
  late Map<RelayUrl, RelayPublishOutcome> openOutcomes;
  final openAccount = WrapKeys.openAccountOf(alice.publicKey);
  late Map<RelayUrl, int> asked;
  late PublishQueue queue;
  late Deliveries deliveries;
  late List<DeliveryState?> states;
  late int timesUnanswered;

  void open({int maxUnreachableRounds = 1000}) {
    asked = {};
    states = [];
    timesUnanswered = 0;
    queue = PublishQueue(
      publishFn: (event, relays, {account}) async => {
        for (final relay in relays)
          relay: () {
            asked.update(relay, (times) => times + 1, ifAbsent: () => 1);
            return (account == openAccount ? openOutcomes : outcomes)[relay]!;
          }(),
      },
      store: MemoryPublishQueueStore(),
      tickInterval: const Duration(milliseconds: 20),
      initialBackoff: const Duration(milliseconds: 5),
      maxBackoff: const Duration(milliseconds: 5),
      maxUnreachableRounds: maxUnreachableRounds,
      onlineSignal: Stream.value(true),
    )..start();
    deliveries = Deliveries(
      store: SqliteLocalStore.inMemory(),
      queue: queue,
      account: alice.publicKey,
      patience: Duration.zero,
      onChanged: () => states.add(deliveries.of('message')['bob']),
      onUnanswered: () => timesUnanswered++,
    );
  }

  Future<void> close() async {
    deliveries.close();
    await queue.dispose();
  }

  setUp(open);
  tearDown(close);

  Future<void> send({int? expiration, bool openly = false}) async {
    final wrap = await alice.sign(
      Nip01Event(
        pubkey: alice.publicKey,
        kind: 1059,
        tags: [
          if (expiration != null) ['expiration', '$expiration'],
        ],
        content: '',
      ),
    );
    await queue.publish(
      wrap,
      relaySet: UrlSet.explicit(['$one', '$two']),
      account: alice.publicKey,
    );
    if (openly) {
      await queue.publish(
        wrap,
        relaySet: UrlSet.explicit(['$one']),
        account: openAccount,
      );
    }
    await deliveries.follow('message', {'bob': wrap.id});
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  DeliveryState? state() => deliveries.of('message')['bob'];
  Map<RelayUrl, String?>? answers() => deliveries.answersOf('message', 'bob');

  test('a message is not sent once a relay refuses it and the other stays '
      'silent, until that one takes it', () async {
    outcomes = {one: _refuses, two: _isGone};
    await send();
    await until(() => state() == DeliveryState.failed);
    expect(states, [DeliveryState.waiting, DeliveryState.failed]);
    expect(answers(), {one: 'pow: 28 bits needed', two: null});
    expect(asked[one], 1);
    expect(asked[two], greaterThanOrEqualTo(3));

    outcomes[two] = const RelayPublishOutcome.accepted();
    await until(() => deliveries.hasArrived('message'));
    expect(answers(), isNull);
  });

  test('a refusal the queue does not take for final is one too', () async {
    outcomes = {
      one: _refuses,
      two: const RelayPublishOutcome.refused('not on the list'),
    };
    await send();
    await until(() => state() == DeliveryState.failed);
    expect(answers(), {one: 'pow: 28 bits needed', two: 'not on the list'});
    expect(timesUnanswered, 0);

    outcomes[two] = const RelayPublishOutcome.accepted();
    await until(() => deliveries.hasArrived('message'));
  });

  test('a message waits while a relay may still take it', () async {
    outcomes = {
      one: _refuses,
      two: const RelayPublishOutcome.refused('rate-limited: slow down'),
    };
    await send();
    await until(() => (asked[two] ?? 0) > 5);
    expect(state(), DeliveryState.waiting);
    expect(answers(), isNull);
  });

  test('a message waits while no relay answers, and says so after three '
      'tries', () async {
    outcomes = {one: _isGone, two: _isGone};
    await send();
    await until(() => state() == DeliveryState.waiting);
    await until(() => answers() != null);
    expect(asked[two], greaterThanOrEqualTo(3));
    expect(answers(), {one: null, two: null});
    await until(() => asked[two]! > 5);
    expect(state(), DeliveryState.waiting);
    expect(timesUnanswered, 1);
    expect(deliveries.unanswered.single.recipient, 'bob');

    outcomes[two] = const RelayPublishOutcome.refused('rate-limited: slowly');
    await until(() => answers() == null);
    expect(state(), DeliveryState.waiting);
    expect(deliveries.unanswered, isEmpty);

    outcomes[two] = const RelayPublishOutcome.accepted();
    await until(() => deliveries.hasArrived('message'));
  });

  test('a message is not sent, and still says why, once the queue gives up on '
      'relays that do not answer', () async {
    await close();
    open(maxUnreachableRounds: 5);
    outcomes = {one: _isGone, two: _isGone};
    await send();
    await until(() => state() == DeliveryState.failed);
    expect(answers(), {one: null, two: null});
    expect(deliveries.unanswered, hasLength(1));

    outcomes[one] = const RelayPublishOutcome.accepted();
    await until(() => deliveries.hasArrived('message'));
  });

  test('a message is not refused while a relay that knows who writes may take '
      'it', () async {
    outcomes = {one: _refuses, two: _refuses};
    openOutcomes = {
      one: const RelayPublishOutcome.refused('rate-limited: slow down'),
    };
    await send(openly: true);
    await until(() => (asked[one] ?? 0) > 5);
    expect(states, isNot(contains(DeliveryState.failed)));
    expect(answers(), isNull);

    openOutcomes[one] = const RelayPublishOutcome.accepted();
    await until(() => deliveries.hasArrived('message'));
    expect(states, isNot(contains(DeliveryState.failed)));
  });

  test('the answer of a relay that knows who writes is the one that '
      'counts', () async {
    outcomes = {one: _refuses, two: _refuses};
    openOutcomes = {one: const RelayPublishOutcome.refused('blocked: not you')};
    await send(openly: true);
    await until(() => state() == DeliveryState.failed);
    expect(answers(), {one: 'blocked: not you', two: 'pow: 28 bits needed'});
  });

  test('a message that expired on its way was not refused', () async {
    outcomes = {one: _isGone, two: _isGone};
    await send(expiration: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 2);
    await until(() => state() == DeliveryState.failed);
    expect(answers(), isNull);
  });
}
