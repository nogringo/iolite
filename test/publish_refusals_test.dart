import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/publish_refusals.dart';

const _factory = Bip340SignerFactory();
const _blocked = RelayPublishOutcome.refused('blocked: not here');

void main() {
  final relay = RelayUrl.parse('wss://profile.test');
  final alice = _factory.createWithNewKeyPair();
  final bob = _factory.createWithNewKeyPair();
  late PublishQueue queue;
  late ProfileRefusals refusals;

  /// What the relay answers to an event.
  late RelayPublishOutcome Function(Nip01Event event) answer;
  late List<Nip01Event> sent;

  setUp(() {
    sent = [];
    answer = (_) => _blocked;
    queue = PublishQueue(
      publishFn: (event, relays, {account}) async {
        sent.add(event);
        return {for (final relay in relays) relay: answer(event)};
      },
      store: MemoryPublishQueueStore(),
    );
    refusals = ProfileRefusals(queue: queue, identity: alice.publicKey);
  });

  tearDown(() async {
    refusals.dispose();
    await queue.dispose();
  });

  Future<Nip01Event> publish(
    int kind, {
    NostrSigner? by,
    int createdAt = 1000,
  }) async {
    final event = await (by ?? alice).sign(
      Nip01Event(
        pubkey: (by ?? alice).publicKey,
        kind: kind,
        tags: const [],
        content: '',
        createdAt: createdAt,
      ),
    );
    await queue.publish(
      event,
      relaySet: UrlSet.explicit([relay]),
      account: alice.publicKey,
    );
    await pumpEventQueue();
    return event;
  }

  test('a refusal from before is known, and one that comes later', () async {
    await publish(0);
    await refusals.open();
    await pumpEventQueue();
    expect(refusals.refusalOf(relay), 'blocked: not here');
    expect(refusals.refusalOf(RelayUrl.parse('wss://other.test')), isNull);

    answer = (_) => const RelayPublishOutcome.accepted();
    await publish(0, createdAt: 1001);
    expect(refusals.refusalOf(relay), isNull);

    answer = (_) => _blocked;
    await publish(10050);
    expect(refusals.refusalOf(relay), 'blocked: not here');
  });

  test('the relay is sent again only what it refused', () async {
    await refusals.open();
    answer = (event) =>
        event.kind == 0 ? const RelayPublishOutcome.accepted() : _blocked;
    await publish(0);
    await publish(10050);
    final latest = await publish(10050, createdAt: 1001);
    sent.clear();

    await refusals.retry(relay);
    await pumpEventQueue();
    expect(sent.map((event) => event.id), [latest.id]);
    expect(refusals.refusalOf(relay), 'blocked: not here');

    answer = (_) => const RelayPublishOutcome.accepted();
    await refusals.retry(relay);
    await pumpEventQueue();
    expect(refusals.refusalOf(relay), isNull);
  });

  test(
    'a relay that fails or does not know who sends refuses nothing',
    () async {
      await refusals.open();
      var createdAt = 1000;
      for (final outcome in const [
        RelayPublishOutcome.refused('error: disk full'),
        RelayPublishOutcome.failed(RelayFailure(RelayFailureKind.unreachable)),
        RelayPublishOutcome.failed(
          RelayFailure(RelayFailureKind.identityNotAllowed, 'auth-required:'),
        ),
        RelayPublishOutcome.failed(RelayFailure(RelayFailureKind.cannotSign)),
      ]) {
        answer = (_) => outcome;
        await publish(0, createdAt: createdAt++);
        expect(refusals.refusalOf(relay), isNull, reason: '$outcome');
      }
    },
  );

  test('a relay that does not let the identity in refuses it, without the '
      'words of the queue', () async {
    await refusals.open();
    answer = (_) => const RelayPublishOutcome.failed(
      RelayFailure(RelayFailureKind.authenticationFailed),
    );
    await publish(0);
    expect(refusals.refusalOf(relay), isEmpty);
  });

  test('neither messages nor what others signed count', () async {
    await refusals.open();
    await publish(1059, by: bob);
    await publish(0, by: bob);
    await publish(1984);
    expect(sent, hasLength(3));
    expect(refusals.refusalOf(relay), isNull);
  });
}
