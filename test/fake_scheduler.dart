import 'dart:async';
import 'dart:convert';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:iolite/src/chat/scheduler_client.dart';

const _factory = Bip340SignerFactory();

class FakeJob {
  final Nip01Event request;
  final Map<String, Object?> payload;
  var status = 'scheduled';

  FakeJob(this.request, this.payload);

  int get at => payload['schedule_at']! as int;
  List<Object?> get relays => payload['relays']! as List<Object?>;
  Nip01Event get event => Nip01Event.fromJson(payload['signed_event']! as Map);
}

/// A scheduler kept in memory, on a relay of its own. It publishes to
/// [target], whatever relays it is told.
class FakeScheduler {
  final MockRelay target;
  final relay = MockRelay();
  final signer = _factory.createWithNewKeyPair();
  final jobs = <FakeJob>[];

  /// Does what it is asked without telling.
  var isMute = false;

  /// Publishes nothing on its own.
  var isStuck = false;

  /// Says no to every job, with this.
  String? refusal;

  final _timers = <Timer>[];
  Future<void> _work = Future.value();

  FakeScheduler(this.target);

  Scheduler get address => (pubkey: signer.publicKey, relay: relay.url);

  /// Says on [index] that it is a scheduler named [name], and where it is.
  Future<void> announce(MockRelay index, String name) async {
    for (final (kind, tags, content) in [
      (
        31990,
        [
          ['d', 'scheduler'],
          ['k', '$kScheduleRequestKind'],
          ['t', 'scheduler'],
        ],
        jsonEncode({'name': name, 'about': 'Sends events later'}),
      ),
      (
        10002,
        [
          ['r', relay.url],
        ],
        '',
      ),
    ]) {
      index.publish(
        await signer.sign(
          Nip01Event(
            pubkey: signer.publicKey,
            kind: kind,
            tags: tags,
            content: content,
          ),
        ),
      );
    }
  }

  Future<void> start() async {
    await relay.start();
    relay.addEventListener((event) {
      _work = _work.then((_) => _receive(event));
    });
  }

  Future<void> _receive(Nip01Event event) async {
    if (event.kind == kScheduleRequestKind) {
      final payload = await signer.decryptNip44(
        ciphertext: event.content,
        senderPubkey: event.pubkey,
      );
      final job = FakeJob(event, jsonDecode(payload) as Map<String, Object?>);
      jobs.add(job);
      if (refusal case final why?) return tell(job, 'error', why);
      await tell(job, 'scheduled');
      final wait = job.at * 1000 - DateTime.now().millisecondsSinceEpoch;
      if (wait > const Duration(days: 20).inMilliseconds) return;
      _timers.add(
        Timer(Duration(milliseconds: wait), () {
          if (job.status == 'scheduled' && !isStuck) publish(job);
        }),
      );
    } else if (event.kind == 5) {
      for (final job in jobs) {
        if (job.request.id != event.getFirstTag('e')) continue;
        if (job.request.pubkey != event.pubkey) continue;
        if (job.status == 'scheduled') {
          await tell(job, 'cancelled');
        } else if (job.status == 'published') {
          await _say(job, 'error', 'too late: the event was already published');
          await _say(job, 'published');
        }
      }
    }
  }

  Future<void> publish(FakeJob job) async {
    target.publish(job.event);
    await tell(job, 'published');
  }

  Future<void> tell(FakeJob job, String status, [String? message]) {
    job.status = status;
    return isMute ? Future.value() : _say(job, status, message);
  }

  Future<void> _say(FakeJob job, String status, [String? message]) async {
    relay.publish(
      await signer.sign(
        Nip01Event(
          pubkey: signer.publicKey,
          kind: kJobFeedbackKind,
          tags: [
            ['r', job.payload['job_id']! as String],
          ],
          content: await signer.encryptNip44(
            plaintext: jsonEncode({'status': status, 'message': ?message}),
            recipientPubkey: job.request.pubkey,
          ),
        ),
      ),
    );
  }

  Future<void> stop() async {
    for (final timer in _timers) {
      timer.cancel();
    }
    await _work;
    await relay.stop();
  }
}
