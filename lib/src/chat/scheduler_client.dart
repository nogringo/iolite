import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:dostr_core/dostr_core.dart';

import 'models.dart';

/// NIP-90: asks a scheduler to publish an event later.
const kScheduleRequestKind = 5905;

/// NIP-90: tells where a request stands.
const kJobFeedbackKind = 7000;

/// How many schedulers may have the same message. Each learns who it is for.
const kMaxSchedulers = 3;

/// A service that publishes events at the time it is told, and the relay where
/// it takes the requests and answers them.
typedef Scheduler = ({String pubkey, RelayUrl relay});

enum ScheduleProblem {
  /// No relay says where a recipient receives messages.
  recipientNotFound,

  /// No relay says where a scheduler takes requests.
  schedulerNotFound,

  /// The scheduler does not answer.
  unreachable,

  /// The scheduler does not want it.
  refused,
}

class ScheduleException implements Exception {
  final ScheduleProblem problem;

  /// What the scheduler answered, when it did.
  final String details;

  const ScheduleException(this.problem, [this.details = '']);

  @override
  String toString() => 'ScheduleException: ${problem.name}, $details';
}

enum JobStatus {
  scheduled,
  published,
  failed,
  cancelled;

  bool get isOver => this != scheduled;
}

/// What a scheduler said of a job: one of the statuses of its spec, and why.
typedef JobFeedback = ({String status, String message, int at});

/// What a scheduler publishes for one recipient. Each has a key of its own, so
/// nothing tells a scheduler that two of them come from the same person.
class ScheduledJob {
  final String id;
  final String recipient;

  /// The key that signed the request. It takes the job back, and reads what
  /// the scheduler says of it.
  final String privateKey;
  final String requestId;
  final Scheduler scheduler;

  var status = JobStatus.scheduled;

  /// The date of the feedback that gave [status], in seconds.
  var statusAt = 0;

  /// Why, when the scheduler says it.
  var detail = '';

  ScheduledJob({
    required this.id,
    required this.recipient,
    required this.privateKey,
    required this.requestId,
    required this.scheduler,
  });

  /// Whether [feedback] changes what is known of the job.
  bool hear(JobFeedback feedback) {
    final said = switch (feedback.status) {
      'published' => JobStatus.published,
      'failed' => JobStatus.failed,
      'cancelled' => JobStatus.cancelled,
      // an `error` about a request it took says that it was taken back too
      // late: another feedback tells what became of it
      _ => null,
    };
    if (said == null || status == JobStatus.published) return false;
    if (said != JobStatus.published && feedback.at <= statusAt) return false;
    status = said;
    statusAt = feedback.at;
    detail = feedback.message;
    return true;
  }

  /// What another device needs to follow the job and to take it back.
  Map<String, Object?> toMap() => {
    'id': id,
    'recipient': recipient,
    'key': privateKey,
    'request': requestId,
    'scheduler': scheduler.pubkey,
    'relay': scheduler.relay,
  };

  static ScheduledJob? tryFromMap(Object? map) => switch (map) {
    {
      'id': final String id,
      'recipient': final String recipient,
      'key': final String privateKey,
      'request': final String requestId,
      'scheduler': final String pubkey,
      'relay': final String url,
    } =>
      switch (RelayUrl.tryParse(url)) {
        final relay? => ScheduledJob(
          id: id,
          recipient: recipient,
          privateKey: privateKey,
          requestId: requestId,
          scheduler: (pubkey: pubkey, relay: relay),
        ),
        null => null,
      },
    _ => null,
  };
}

/// What is said to a scheduler, and how its answers are read. Nothing is
/// signed by a key of the user.
class SchedulerClient {
  final RelayManager relayManager;
  final RelayReqs reqs;
  final RelayPublishes publishes;
  final LocalSignerFactory signerFactory;

  /// How long a scheduler has to answer.
  final Duration timeout;

  /// How long the others have to answer once one has the message.
  final Duration grace;
  static final _random = Random.secure();

  SchedulerClient({
    required this.relayManager,
    required this.reqs,
    required this.publishes,
    required this.signerFactory,
    required this.timeout,
    required this.grace,
  });

  /// A job that has [scheduler] publish [event] on [relays] at [at], and the
  /// request for it.
  Future<(ScheduledJob, Nip01Event)> prepare(
    Nip01Event event, {
    required Scheduler scheduler,
    required String recipient,
    required List<RelayUrl> relays,
    required int at,
  }) async {
    final id = hexOf([for (var i = 0; i < 32; i++) _random.nextInt(256)]);
    final (:privateKey, publicKey: _) = signerFactory.generateKeyPair();
    final request = await _as(
      privateKey,
      (signer) async => signer.sign(
        Nip01Event(
          pubkey: signer.publicKey,
          kind: kScheduleRequestKind,
          tags: [
            ['p', scheduler.pubkey],
            ['encrypted'],
          ],
          content: await signer.encryptNip44(
            plaintext: jsonEncode({
              'job_id': id,
              'schedule_at': at,
              'signed_event': event.toJson(),
              'relays': _reachable(relays),
            }),
            recipientPubkey: scheduler.pubkey,
          ),
        ),
      ),
    );
    final job = ScheduledJob(
      id: id,
      recipient: recipient,
      privateKey: privateKey,
      requestId: request.id,
      scheduler: scheduler,
    );
    return (job, request);
  }

  static const _maxRelays = 20;

  static final _privateHost = RegExp(
    r'^wss?://(localhost|127\.|10\.|192\.168\.|169\.254\.'
    r'|172\.(1[6-9]|2\d|3[01])\.|\[(::1|f[cd]|fe[89ab]))',
  );

  /// Those of [relays] a scheduler can write to: it refuses the whole request
  /// for one relay of a private network, such as the one some run on their
  /// phone, or for too many of them.
  static List<RelayUrl> _reachable(List<RelayUrl> relays) {
    final public = relays.whereNot((url) => url.startsWith(_privateHost));
    return (public.isEmpty ? relays : public).take(_maxRelays).toList();
  }

  /// What [scheduler] says of the jobs [ids].
  static Filter feedbackOn(Iterable<String> ids, Scheduler scheduler) => Filter(
    kinds: [kJobFeedbackKind],
    authors: [scheduler.pubkey],
    tags: {'r': ids.toList()},
  );

  /// Sends each request to the scheduler of its job, and gives the schedulers
  /// that did not take all of theirs. Throws a [ScheduleException] when none
  /// did.
  Future<List<Scheduler>> submitToEach(
    List<(ScheduledJob, Nip01Event)> requests,
  ) async {
    final asked = groupBy(requests, (request) => request.$1.scheduler);
    final problems = {
      for (final scheduler in asked.keys)
        scheduler: const ScheduleException(ScheduleProblem.unreachable),
    };
    final tooLate = Completer<void>();
    Timer? lastCall;
    Future<void> ask(Scheduler scheduler) async {
      try {
        await submit(scheduler, asked[scheduler]!, until: tooLate.future);
        problems.remove(scheduler);
        lastCall ??= Timer(grace, tooLate.complete);
      } on ScheduleException catch (e) {
        problems[scheduler] = e;
      }
    }

    await Future.any([Future.wait(asked.keys.map(ask)), tooLate.future]);
    lastCall?.cancel();
    if (problems.length < asked.length) return problems.keys.toList();
    throw problems.values.firstWhere(
      (e) => e.problem == ScheduleProblem.refused,
      orElse: () => problems.values.first,
    );
  }

  /// Sends each request to [scheduler], and ends once it said that it has them
  /// all. Throws a [ScheduleException] as soon as it does not take one, or when
  /// it did not answer [until] then.
  ///
  /// The `OK` of the relay is not enough: a scheduler may read its requests on
  /// a relay that is not its own, which keeps them whether it is there or not.
  Future<void> submit(
    Scheduler scheduler,
    List<(ScheduledJob, Nip01Event)> requests, {
    Future<void>? until,
  }) async {
    final answered = Completer<ScheduleException?>();
    void end([ScheduleException? problem]) {
      if (!answered.isCompleted) answered.complete(problem);
    }

    const silence = ScheduleException(ScheduleProblem.unreachable);
    unawaited(until?.then((_) => end(silence)));
    final relay = scheduler.relay;
    final isConnected = (await relayManager.connectRelay(relay)).connected;
    // a request sent now would come after the one that takes it back
    if (!isConnected || answered.isCompleted) throw silence;
    final unanswered = {for (final (job, _) in requests) job.id: job};

    void refuse(ScheduledJob job, String why) {
      // there is nothing to take back then, unlike when an answer got lost
      job.status = JobStatus.failed;
      end(ScheduleException(ScheduleProblem.refused, why));
    }

    Future<void> hear(Nip01Event event) async {
      final job = unanswered[event.getFirstTag('r')];
      final feedback = job == null ? null : await read(event, job);
      if (job == null || feedback == null) return;
      switch (feedback.status) {
        case 'scheduled' || 'published':
          job.hear(feedback);
          unanswered.remove(job.id);
          if (unanswered.isEmpty) end();
        case 'error' || 'failed' || 'cancelled':
          refuse(job, feedback.message);
      }
    }

    Future<void> send(ScheduledJob job, Nip01Event request) async {
      final outcomes = await publishes
          .publish(
            request,
            relays: [relay],
            auth: const AuthPolicy.never(),
            timeout: timeout,
          )
          .done;
      final outcome = outcomes[relay]!;
      switch (outcome.status) {
        case RelayPublishStatus.accepted:
          break;
        case RelayPublishStatus.refused:
          refuse(job, outcome.message);
        default:
          end(silence);
      }
    }

    final answers = reqs
        .req(
          relays: {
            relay: [feedbackOn(unanswered.keys, scheduler)],
          },
          closeOnEose: false,
          auth: const AuthPolicy.never(),
          timeout: timeout,
        )
        .events
        .asyncMap((received) => hear(received.event))
        .listen(null, onDone: () => end(silence));
    for (final (job, request) in requests) {
      unawaited(send(job, request));
    }
    final problem = await answered.future;
    await answers.cancel();
    if (problem != null) throw problem;
  }

  /// What [event], a feedback of the scheduler of [job], says of it. Null when
  /// it cannot be read.
  Future<JobFeedback?> read(Nip01Event event, ScheduledJob job) async {
    final Object? said;
    try {
      said = jsonDecode(
        await _as(
          job.privateKey,
          (signer) => signer.decryptNip44(
            ciphertext: event.content,
            senderPubkey: event.pubkey,
          ),
        ),
      );
    } on SignerRequestException {
      return null;
    } on FormatException {
      return null;
    }
    return switch (said) {
      {'status': final String status} => (
        status: status,
        message: switch (said['message']) {
          final String message => message,
          _ => '',
        },
        at: event.createdAt,
      ),
      _ => null,
    };
  }

  /// Asks for [job] to be dropped.
  Future<Nip01Event> cancellationOf(ScheduledJob job) => _as(
    job.privateKey,
    (signer) => signer.sign(
      Nip01Event(
        pubkey: signer.publicKey,
        kind: kDeletionKind,
        tags: [
          ['e', job.requestId],
          ['k', '$kScheduleRequestKind'],
          ['p', job.scheduler.pubkey],
        ],
        content: '',
      ),
    ),
  );

  Future<T> _as<T>(
    String privateKey,
    Future<T> Function(NostrSigner signer) ask,
  ) async {
    final signer = signerFactory.create(privateKey);
    try {
      return await ask(signer);
    } finally {
      await signer.dispose();
    }
  }
}
