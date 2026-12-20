import 'package:collection/collection.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip59/dostr_nip59.dart';

import '../profiles.dart';
import 'models.dart';
import 'scheduler_client.dart';

/// NIP-89: says what an app or a service does.
const kHandlerKind = 31990;

/// A scheduler, as it announces itself.
typedef KnownScheduler = ({String pubkey, String? name, String? about});

/// Finds the schedulers that announce themselves, and tries one before it is
/// trusted with a message.
class SchedulerDirectory {
  final SchedulerClient client;

  /// Where the announcements and the relay lists are looked for.
  final List<RelayUrl> indexers;

  SchedulerDirectory(this.client, {List<RelayUrl>? indexers})
    : indexers = indexers ?? defaultIndexerRelays;

  /// Those that announce themselves as the spec says, the latest first. Other
  /// services use the same kind for something else: the `t` tag tells them
  /// apart.
  Future<List<KnownScheduler>> find() async {
    final announced = <String, Nip01Event>{};
    final kind = '$kScheduleRequestKind';
    await for (final event in _read(
      Filter(
        kinds: [kHandlerKind],
        tags: {
          'k': [kind],
          't': ['scheduler'],
        },
      ),
    )) {
      if (!event.getTags('k').contains(kind)) continue;
      if (!event.getTags('t').contains('scheduler')) continue;
      final known = announced[event.pubkey];
      if (known == null || event.createdAt > known.createdAt) {
        announced[event.pubkey] = event;
      }
    }
    return [
      for (final event in announced.values.sorted(
        (a, b) => b.createdAt.compareTo(a.createdAt),
      ))
        (
          pubkey: event.pubkey,
          name: Profile.fromContent(event.content).name,
          about: aboutIn(event.content),
        ),
    ];
  }

  /// Has the scheduler [pubkey] take a job that carries no message, then drop
  /// it, on each of its relays and of [hints]. Gives it with the first one
  /// where it answers, or throws a [ScheduleException].
  Future<Scheduler> reach(
    String pubkey, {
    List<RelayUrl> hints = const [],
  }) async {
    final relays = {...hints, ...await _relaysOf(pubkey, hints)}.take(_tried);
    if (relays.isEmpty) {
      throw const ScheduleException(ScheduleProblem.schedulerNotFound);
    }
    final schedulers = [
      for (final relay in relays) (pubkey: pubkey, relay: relay),
    ];
    final problems = await Future.wait(schedulers.map(_try));
    final works = problems.indexOf(null);
    if (works >= 0) return schedulers[works];
    throw problems.nonNulls.firstWhere(
      (e) => e.problem == ScheduleProblem.refused,
      orElse: () => problems.first!,
    );
  }

  static const _tried = 4;

  /// Those where [pubkey] both reads and writes come first: it answers there.
  Future<List<RelayUrl>> _relaysOf(String pubkey, List<RelayUrl> hints) async {
    Nip01Event? list;
    await for (final event in _read(
      Filter(kinds: [10002], authors: [pubkey]),
      also: hints,
    )) {
      if (event.createdAt > (list?.createdAt ?? -1)) list = event;
    }
    if (list == null) return const [];
    final read = readRelaysOf(list);
    final written = writeRelaysOf(list).toSet();
    return [
      ...read.where(written.contains),
      ...read.whereNot(written.contains),
    ];
  }

  Stream<Nip01Event> _read(Filter filter, {List<RelayUrl> also = const []}) =>
      client.reqs
          .req(
            relays: {
              for (final relay in {...indexers, ...also}) relay: [filter],
            },
            auth: const AuthPolicy.never(),
          )
          .events
          .map((received) => received.event);

  Future<ScheduleException?> _try(Scheduler scheduler) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final (job, request) = await client.prepare(
      await _nothing(now + const Duration(hours: 1).inSeconds),
      scheduler: scheduler,
      recipient: '',
      relays: [scheduler.relay],
      at: now + const Duration(days: 1).inSeconds,
    );
    ScheduleException? problem;
    try {
      await client.submit(scheduler, [(job, request)]);
    } on ScheduleException catch (e) {
      problem = e;
    }
    if (!job.status.isOver) {
      await client.publishes
          .publish(
            await client.cancellationOf(job),
            relays: [scheduler.relay],
            auth: const AuthPolicy.never(),
            timeout: const Duration(seconds: 5),
          )
          .done;
    }
    return problem;
  }

  /// A gift wrap with no message in it, between two keys that are thrown away.
  /// It expires before it is due, in case it is not taken back.
  Future<Nip01Event> _nothing(int expiresAt) async {
    final signer = client.signerFactory.createWithNewKeyPair();
    final recipient = client.signerFactory.generateKeyPair().publicKey;
    try {
      return await signer.sign(
        Nip01Event(
          pubkey: signer.publicKey,
          kind: GiftWrap.kGiftWrapEventKind,
          tags: [
            ['p', recipient],
            ['expiration', '$expiresAt'],
          ],
          content: await signer.encryptNip44(
            plaintext: '{}',
            recipientPubkey: recipient,
          ),
        ),
      );
    } finally {
      await signer.dispose();
    }
  }
}

/// What a profile or an announcement says of itself.
String? aboutIn(String content) => switch (settingsIn(content)['about']) {
  final String about when about.trim().isNotEmpty => about.trim(),
  _ => null,
};
