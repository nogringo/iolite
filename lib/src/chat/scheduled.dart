import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';

import 'chat_store.dart';
import 'deliveries.dart';
import 'models.dart';
import 'relay_history.dart';
import 'scheduler_client.dart';

/// A message that goes out at its `created_at`.
class ScheduledMessage {
  final ChatMessage message;

  /// One per recipient and per scheduler that has the message: the first to
  /// publish is enough. None for a note to oneself, and for a member of a group
  /// who does not say where they receive messages.
  final List<ScheduledJob> jobs;

  /// Whether the schedulers have all the [jobs].
  bool isLeft;

  /// Whether the user took it back, and a scheduler did not confirm yet.
  bool isWithdrawing;

  /// Whether the user took it back to write it again.
  bool becomesDraft;

  /// Those the message is sent to by other means since.
  final Set<String> _handedOver;

  /// Whether it is among the messages of its conversation.
  var _isOut = false;
  Completer<bool>? _withdrawal;

  ScheduledMessage(
    this.message, {
    required this.jobs,
    this.isLeft = false,
    this.isWithdrawing = false,
    this.becomesDraft = false,
    Set<String>? handedOver,
  }) : _handedOver = handedOver ?? {};

  String get id => message.id;

  /// When it goes out, in seconds.
  int get at => message.createdAt;

  bool get isOut => _isOut;

  /// Why no scheduler will send it to someone, empty when they do not say it.
  /// Null when one will.
  String? get refusal {
    for (final own in groupBy(jobs, (job) => job.recipient).values) {
      if (_stateOf(own) != JobStatus.failed) continue;
      return own.map((job) => job.detail).firstWhereOrNull(_isSaid) ?? '';
    }
    return null;
  }

  static bool _isSaid(String detail) => detail.isNotEmpty;

  /// The schedulers that may still send it.
  Set<Scheduler> get holders => {
    for (final job in jobs)
      if (!job.status.isOver) job.scheduler,
  };

  /// What became of the message for a recipient, whose jobs are [own]:
  /// published once, still held by a scheduler, or failed with each.
  static JobStatus _stateOf(Iterable<ScheduledJob> own) {
    final statuses = {for (final job in own) job.status};
    return [
      JobStatus.published,
      JobStatus.scheduled,
    ].firstWhere(statuses.contains, orElse: () => JobStatus.failed);
  }

  Map<String, Object?> toMap() => {
    'rumor': message.rumor.toJson(),
    'expiration': message.expiresAt,
    'isLeft': isLeft,
    'isWithdrawing': isWithdrawing,
    'becomesDraft': becomesDraft,
    'handedOver': _handedOver.toList(),
    'jobs': [
      for (final job in jobs)
        {
          ...job.toMap(),
          'status': job.status.name,
          'statusAt': job.statusAt,
          'detail': job.detail,
        },
    ],
  };

  static ScheduledMessage fromMap(Map<String, Object?> map) => ScheduledMessage(
    ChatMessage.fromRumor(
      Nip01Event.fromJson(map['rumor']! as Map),
      expiresAt: map['expiration'] as int?,
    ),
    isLeft: map['isLeft']! as bool,
    isWithdrawing: map['isWithdrawing']! as bool,
    becomesDraft: map['becomesDraft']! as bool,
    handedOver: (map['handedOver']! as List).cast<String>().toSet(),
    jobs: [
      for (final job in (map['jobs']! as List).cast<Map<String, Object?>>())
        ScheduledJob.tryFromMap(job)!
          ..status = JobStatus.values.byName(job['status']! as String)
          ..statusAt = job['statusAt']! as int
          ..detail = job['detail']! as String,
    ],
  );
}

/// The messages left with schedulers (NIP-90 services for kind 5905), until
/// each recipient has theirs. Several may have the same message: what they
/// publish is one event, which the relays keep once.
class ScheduledMessages {
  final ChatStore store;
  final PublishQueue queue;
  final SchedulerClient client;

  /// The identity, whose queue takes the messages back.
  final String account;

  /// A message went out, or its time came.
  final Future<void> Function(ScheduledMessage scheduled) onOut;

  /// Everyone has a message.
  final Future<void> Function(ScheduledMessage scheduled) onArrived;

  /// The schedulers gave a message back: nobody gets it.
  final Future<void> Function(ScheduledMessage scheduled) onWithdrawn;
  final void Function() onChanged;

  final _entries = <String, ScheduledMessage>{};
  final _histories = <RelayHistory>[];

  /// The jobs [_histories] ask about.
  var _followed = <String>{};

  /// What [close] waits for.
  final _work = <Future<void>>{};
  Timer? _timer;
  var _started = false;
  var _closed = false;

  /// A scheduler says that it published once the relays answered.
  static const _patience = 15;

  /// How long after its time a message that was taken back waits for a
  /// scheduler that does not answer. One that was down that long drops it.
  static const _lateness = 24 * 60 * 60;

  /// A scheduler forgets what is older.
  static const _followedFor = 30 * 24 * 60 * 60;

  ScheduledMessages({
    required this.store,
    required this.queue,
    required this.client,
    required this.account,
    required this.onOut,
    required this.onArrived,
    required this.onWithdrawn,
    required this.onChanged,
  });

  /// Those that did not go out yet, the next one first.
  List<ScheduledMessage> get waiting => [
    for (final entry in _entries.values)
      if (entry.isLeft && !entry._isOut) entry,
  ]..sort((a, b) => a.at.compareTo(b.at));

  bool has(String id) => _entries.containsKey(id);

  /// Whether what the scheduler says of a message due [at] can still be known.
  static bool isFollowed(int at) => at > _now() - _followedFor;

  /// Takes what this device kept out of the store.
  Future<void> open() async {
    for (final entry in await store.scheduled()) {
      _entries[entry.id] = entry;
      final isUnknown = entry.jobs.any((job) => !job.status.isOver);
      if (!entry.isLeft) {
        // cut off before the scheduler had it all: the user was told nothing
        await _callOff(entry);
      } else if (isUnknown && !entry.isWithdrawing && !isFollowed(entry.at)) {
        for (final job in entry.jobs) {
          if (!job.status.isOver) job.status = JobStatus.published;
        }
      }
    }
    _review();
    await Future.wait(_work.toList());
  }

  void start() {
    _started = true;
    _listen();
  }

  /// Tries now the schedulers that were out of reach. The timers of a device
  /// that slept are late.
  void retryNow() {
    for (final history in _histories) {
      history.retryNow();
    }
    _review();
  }

  /// Leaves [entry] with its schedulers: each gets the [requests] of its jobs,
  /// all or none. Gives those that did not take them, whose jobs go, or throws
  /// a [ScheduleException] when none did. [onTaken] tells the other devices of
  /// the user.
  Future<List<Scheduler>> leave(
    ScheduledMessage entry, {
    required List<(ScheduledJob, Nip01Event)> requests,
    required Future<void> Function() onTaken,
  }) async {
    var missing = const <Scheduler>[];
    if (requests.isNotEmpty) {
      _entries[entry.id] = entry;
      await _save(entry);
      try {
        missing = await client.submitToEach(requests);
      } on ScheduleException {
        if (!_closed) await _callOff(entry);
        rethrow;
      }
      if (_closed) return missing;
      for (final scheduler in missing) {
        // the answer may be all that got lost
        await _cancel(entry, scheduler: scheduler);
        entry.jobs.removeWhere((job) => job.scheduler == scheduler);
      }
    }
    await keep(entry, onKept: onTaken);
    return missing;
  }

  /// Follows [entry], which its schedulers have.
  Future<void> keep(
    ScheduledMessage entry, {
    Future<void> Function()? onKept,
  }) async {
    if (_entries[entry.id]?.isLeft ?? false) return;
    _entries[entry.id] = entry..isLeft = true;
    await _save(entry);
    await onKept?.call();
    _listen();
    _review();
    onChanged();
  }

  /// Takes the message [id] back, and says once each scheduler answered whether
  /// it was still in time. With [toDraft], its text is then one to write again.
  Future<bool> withdraw(String id, {bool toDraft = false}) async {
    final entry = _entries[id];
    if (entry == null || entry._isOut) return false;
    final withdrawal = entry._withdrawal ??= Completer();
    if (!entry.isWithdrawing) {
      entry
        ..isWithdrawing = true
        ..becomesDraft = toDraft;
      await _save(entry);
      await _cancel(entry);
      _settle(entry);
      onChanged();
    }
    return withdrawal.future;
  }

  /// Takes back all that did not go out, for an account that is deleted. The
  /// queue still does it once it forgot the account.
  Future<void> withdrawAll() async {
    for (final entry in _entries.values.toList()) {
      await _cancel(entry, outlivesAccount: true);
    }
  }

  /// Has the schedulers drop what they did not publish of the message [id],
  /// which the user took back since it is due.
  Future<void> drop(String id) async {
    final entry = _entries[id];
    if (entry != null) await _cancel(entry);
  }

  /// Those of the message [id] no scheduler reached yet. Empty before it is
  /// due.
  Map<String, DeliveryState> deliveriesOf(String id) {
    final entry = _entries[id];
    return entry == null || !entry._isOut ? const {} : _deliveriesOf(entry);
  }

  Map<String, DeliveryState> _deliveriesOf(ScheduledMessage entry) {
    final jobs = groupBy(entry.jobs, (job) => job.recipient);
    final isLate = entry.at + _patience <= _now();
    return {
      for (final recipient in entry.message.participants)
        if (recipient != account && !entry._handedOver.contains(recipient))
          recipient: ?switch (ScheduledMessage._stateOf(
            jobs[recipient] ?? const [],
          )) {
            JobStatus.published => null,
            JobStatus.scheduled =>
              isLate ? DeliveryState.waiting : DeliveryState.sending,
            JobStatus.failed || JobStatus.cancelled => DeliveryState.failed,
          },
    };
  }

  /// The message [id] goes to [recipient] by other means.
  Future<void> handOver(String id, String recipient) async {
    final entry = _entries[id];
    if (entry == null || !entry._handedOver.add(recipient)) return;
    await _save(entry);
    await _cancel(entry, recipient: recipient);
    _settle(entry);
  }

  /// Stops following the messages [ids].
  Future<void> forget(Iterable<String> ids) async {
    final known = ids.where(_entries.containsKey).toList();
    if (known.isEmpty) return;
    for (final id in known) {
      final withdrawal = _entries.remove(id)!._withdrawal;
      if (withdrawal != null && !withdrawal.isCompleted) {
        withdrawal.complete(true);
      }
    }
    await store.deleteScheduled(known);
    _listen();
  }

  Future<void> _callOff(ScheduledMessage entry) async {
    await _cancel(entry);
    _entries.remove(entry.id);
    await store.deleteScheduled([entry.id]);
  }

  /// Asks for the jobs of [entry] that are not over to be dropped, all of them,
  /// those for [recipient] or those of [scheduler].
  Future<void> _cancel(
    ScheduledMessage entry, {
    String? recipient,
    Scheduler? scheduler,
    bool outlivesAccount = false,
  }) async {
    for (final job in entry.jobs) {
      if (job.status.isOver) continue;
      if (recipient != null && recipient != job.recipient) continue;
      if (scheduler != null && scheduler != job.scheduler) continue;
      await queue.publish(
        await client.cancellationOf(job),
        relaySet: UrlSet.explicit([job.scheduler.relay]),
        account: outlivesAccount ? null : account,
      );
    }
  }

  /// Asks the schedulers where the jobs that are not over stand.
  void _listen() {
    if (!_started || _closed) return;
    final jobs = <Scheduler, List<String>>{};
    for (final entry in _entries.values) {
      for (final job in entry.jobs) {
        if (!entry.isLeft || job.status.isOver) continue;
        jobs.putIfAbsent(job.scheduler, () => []).add(job.id);
      }
    }
    final ids = {for (final some in jobs.values) ...some};
    if (ids.isNotEmpty && _followed.containsAll(ids)) return;
    for (final history in _histories) {
      unawaited(history.close());
    }
    _histories.clear();
    _followed = ids;
    jobs.forEach((scheduler, ids) {
      _histories.add(
        RelayHistory(
          relayManager: client.relayManager,
          reqs: client.reqs,
          store: store,
          lane: scheduler.pubkey,
          relays: [scheduler.relay],
          filter: SchedulerClient.feedbackOn(ids, scheduler),
          auth: const AuthPolicy.never(),
          onEvent: _receive,
          onOutcomes: (_) {},
        )..open(),
      );
    });
  }

  Future<void> _receive(Nip01Event feedback) async {
    final id = feedback.getFirstTag('r');
    for (final entry in _entries.values.toList()) {
      for (final job in entry.jobs) {
        if (job.id != id || job.scheduler.pubkey != feedback.pubkey) continue;
        return _track(_read(feedback, entry, job));
      }
    }
  }

  Future<void> _read(
    Nip01Event event,
    ScheduledMessage entry,
    ScheduledJob job,
  ) async {
    final feedback = await client.read(event, job);
    if (_closed || feedback == null || !job.hear(feedback)) return;
    await _save(entry);
    _settle(entry);
    onChanged();
  }

  /// Lets go of the messages that are due, and waits for the next one.
  void _review() {
    if (_closed) return;
    _entries.values.toList().forEach(_settle);
    _timer?.cancel();
    final now = _now();
    final next = [
      for (final entry in _entries.values)
        for (final at in [
          entry.at,
          entry.at + _patience,
          if (entry.isWithdrawing) entry.at + _lateness,
        ])
          if (at > now) at,
    ];
    if (next.isEmpty) return;
    // a timer of the web overflows past 24 days and fires at once
    final wait = Duration(seconds: (next.reduce(min) - now).clamp(0, 86400));
    _timer = Timer(wait, () {
      _review();
      onChanged();
    });
  }

  void _settle(ScheduledMessage entry) {
    if (_closed || !entry.isLeft || _entries[entry.id] != entry) return;
    if (!entry._isOut) {
      final isPublished = entry.jobs.any(
        (job) => job.status == JobStatus.published,
      );
      if (entry.isWithdrawing) {
        if (!isPublished) {
          if (entry.holders.isEmpty || entry.at + _lateness <= _now()) {
            // the store keeps it until it is done
            _entries.remove(entry.id);
            _track(_giveBack(entry));
          }
          return;
        }
        entry.isWithdrawing = false;
        _answer(entry, false);
      } else if (!isPublished && entry.at > _now()) {
        return;
      }
      entry._isOut = true;
      _track(onOut(entry).then((_) => _letGo(entry)));
      return;
    }
    _track(_letGo(entry));
  }

  /// Stops following [entry] once everyone has it.
  Future<void> _letGo(ScheduledMessage entry) async {
    if (_deliveriesOf(entry).isNotEmpty) return;
    // past that, what became of it is only assumed
    if (has(entry.id) && isFollowed(entry.at)) await onArrived(entry);
    await forget([entry.id]);
  }

  Future<void> _giveBack(ScheduledMessage entry) async {
    await onWithdrawn(entry);
    await store.deleteScheduled([entry.id]);
    _listen();
    _answer(entry, true);
    onChanged();
  }

  static void _answer(ScheduledMessage entry, bool inTime) {
    final withdrawal = entry._withdrawal;
    if (withdrawal != null && !withdrawal.isCompleted) {
      withdrawal.complete(inTime);
    }
  }

  Future<void> _save(ScheduledMessage entry) => store.putScheduled(entry);

  Future<void> _track(Future<void> work) {
    _work.add(work);
    return work.whenComplete(() => _work.remove(work));
  }

  static int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  Future<void> close() async {
    _closed = true;
    _timer?.cancel();
    await Future.wait(_histories.map((history) => history.close()));
    _histories.clear();
    await Future.wait(_work.toList());
  }
}
