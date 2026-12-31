import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip59/dostr_nip59.dart';

import 'calls/call_signals.dart';
import 'publish_refusals.dart';
import 'wrap_work.dart';

enum MessageRelayVerdict {
  /// It gives a message to its recipient, and shows it to nobody else.
  protects,

  /// It shows the messages to whoever asks. They are encrypted, but not who
  /// receives them nor when.
  exposes,

  /// It takes a message for anyone, and gives it to its members only.
  membersOnly,

  /// It takes a message, and its recipient does not get it.
  withholds,

  /// It wants to know who sends a message, and the random key of the message
  /// is not enough for it. iolite does not tell it who writes to whom.
  refusesAnonymous,

  /// It takes no message for the identity.
  refuses,

  silent,

  /// It failed, or said too little to tell.
  unknown,
}

/// The detail is what the relay said, empty when it said nothing.
///
/// [refusesCalls] when it takes messages and no step of a call. It is not asked
/// of a relay that fails the messages, nor of one that only takes those of its
/// members: the devices of the identity would have to open the test.
typedef MessageRelayCheck = ({
  MessageRelayVerdict verdict,
  String detail,
  bool refusesCalls,
});

/// Finds out what relays do with the messages they get, by sending them one.
///
/// What a relay says of itself (NIP-11) is no help: some claim NIP-17 and show
/// the messages of everyone.
class MessageRelayChecks {
  final RelayManager relayManager;
  final RelayReqs reqs;
  final RelayPublishes publishes;
  final LocalSignerFactory signerFactory;

  /// The pubkey of the identity, which signs nothing here.
  final String identity;

  /// Called with the id of a test message before it goes to the identity.
  final Future<void> Function(String eventId) onSendToIdentity;

  /// How long a relay may take to answer each step.
  final Duration timeout;

  var _checks = <RelayUrl, Future<MessageRelayCheck>>{};

  MessageRelayChecks({
    required this.relayManager,
    required this.reqs,
    required this.publishes,
    required this.signerFactory,
    required this.identity,
    required this.onSendToIdentity,
    this.timeout = const Duration(seconds: 8),
  });

  /// Checks [relay], once until [forget] when it gave a verdict.
  Future<MessageRelayCheck> check(RelayUrl relay) =>
      _checks[relay] ??= _checkOnce(relay);

  /// A check that still runs keeps its own map, and leaves the next one alone.
  void forget() => _checks = {};

  /// Whether no step of a call reaches the identity through [relays]. One that
  /// is silent while another refuses is down.
  Future<bool> refuseCalls(List<RelayUrl> relays) async {
    final checks = await Future.wait(relays.map(check));
    return checks.any((check) => check.refusesCalls) &&
        checks.every(
          (check) =>
              check.refusesCalls || check.verdict == MessageRelayVerdict.silent,
        );
  }

  Future<MessageRelayCheck> _checkOnce(RelayUrl relay) async {
    final checks = _checks;
    var isKept = false;
    try {
      final check = await _check(relay);
      isKept =
          check.verdict != MessageRelayVerdict.silent &&
          check.verdict != MessageRelayVerdict.unknown;
      return check;
    } finally {
      if (!isKept) checks.remove(relay)?.ignore();
    }
  }

  Future<MessageRelayCheck> _check(RelayUrl relay) async {
    if (!(await relayManager.connectRelay(relay)).connected) {
      return _verdict(MessageRelayVerdict.silent);
    }
    final signers = List.generate(
      4,
      (_) => signerFactory.createWithNewKeyPair(),
    );
    final [recipient, outsider, sender, ownSender] = signers;
    try {
      final message = await _messageTo(recipient.publicKey, sender);
      var refusal = await _send(message, relay, sender);
      // it may take messages only for who chose it
      if (refusal?.verdict == MessageRelayVerdict.refuses &&
          await _choose(relay, recipient)) {
        refusal = await _send(message, relay, sender);
      }
      if (refusal == null) {
        final unread = await _readBack(message, relay, recipient);
        if (unread != null &&
            unread.verdict != MessageRelayVerdict.membersOnly) {
          return unread;
        }
        final (:verdict, :detail, refusesCalls: _) =
            await _leak(message, relay, outsider) ??
            unread ??
            _verdict(MessageRelayVerdict.protects);
        return (
          verdict: verdict,
          detail: detail,
          refusesCalls: await _refusesCalls(relay, recipient.publicKey),
        );
      }
      if (refusal.verdict != MessageRelayVerdict.refuses &&
          refusal.verdict != MessageRelayVerdict.refusesAnonymous) {
        return refusal;
      }
      // it may take messages for its members, and the identity be one
      final own = await _messageTo(identity, ownSender);
      await onSendToIdentity(own.id);
      return await _send(own, relay, ownSender) ??
          await _leak(own, relay, outsider) ??
          _verdict(MessageRelayVerdict.protects);
    } finally {
      for (final signer in signers) {
        await relayManager.closeConnection(_connectionOf(signer, relay));
        await signer.dispose();
      }
    }
  }

  /// Has [recipient] say that it receives its messages on [relay], and nowhere
  /// else than there. Whether [relay] took it.
  Future<bool> _choose(RelayUrl relay, NostrSigner recipient) async {
    final list = await recipient.sign(
      Nip01Event(
        pubkey: recipient.publicKey,
        kind: 10050,
        tags: [
          ['relay', relay],
          _soonGone(),
        ],
        content: '',
      ),
    );
    final outcomes = await publishes
        .publish(
          list,
          relays: [relay],
          auth: AuthPolicy.allow(recipient),
          timeout: timeout,
        )
        .done;
    return outcomes[relay]?.status == RelayPublishStatus.accepted;
  }

  /// NIP-40: an hour is enough for a check.
  static List<String> _soonGone() => [
    'expiration',
    '${DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600}',
  ];

  /// A gift wrap with no message in it, which whoever opens it drops.
  Future<Nip01Event> _messageTo(String recipient, NostrSigner sender) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return signWithWork(
      Nip01Event(
        pubkey: sender.publicKey,
        kind: GiftWrap.kGiftWrapEventKind,
        tags: [
          ['p', recipient],
          _soonGone(),
        ],
        content: await sender.encryptNip44(
          plaintext: '{}',
          recipientPubkey: recipient,
        ),
        // NIP-59: as old as a gift wrap may look
        createdAt: now - const Duration(days: 2).inSeconds,
      ),
      sender,
      work: kWrapWork,
    );
  }

  /// Sends [message] as iolite sends them: it authenticates only when [relay]
  /// asks for it, and as [sender], the random key of the message. Null when
  /// [relay] took it.
  Future<MessageRelayCheck?> _send(
    Nip01Event message,
    RelayUrl relay,
    NostrSigner sender,
  ) async {
    final outcomes = await publishes
        .publish(
          message,
          relays: [relay],
          auth: AuthPolicy.allow(sender),
          timeout: timeout,
        )
        .done;
    final outcome = outcomes[relay]!;
    return switch (outcome.status) {
      RelayPublishStatus.accepted => null,
      RelayPublishStatus.refused
          when outcome.message.startsWith('auth-required') =>
        _verdict(MessageRelayVerdict.refusesAnonymous),
      RelayPublishStatus.refused => _refusal(
        MessageRelayVerdict.refuses,
        outcome.message,
      ),
      _ when outcome.failure?.kind == RelayFailureKind.authenticationFailed =>
        _verdict(MessageRelayVerdict.refusesAnonymous),
      _ => _verdict(MessageRelayVerdict.silent),
    };
  }

  /// Whether [relay] turns down a step of a call to [recipient], whose messages
  /// it takes.
  Future<bool> _refusesCalls(RelayUrl relay, String recipient) async {
    final (:event, :key) = await wrapCallEvent(
      callEvent(
        CallSignalKind.hangup,
        sender: recipient,
        recipient: recipient,
        callId: 'check',
      ),
      recipient: recipient,
      signerFactory: signerFactory,
    );
    try {
      final outcomes = await publishes
          .publish(
            event,
            relays: [relay],
            auth: AuthPolicy.allow(key),
            timeout: timeout,
          )
          .done;
      return refusesForGood(outcomes[relay]!);
    } finally {
      await relayManager.closeConnection(_connectionOf(key, relay));
      await key.dispose();
    }
  }

  /// Reads the messages of [recipient] as iolite reads those of the identity.
  /// Null when [message] is among them.
  Future<MessageRelayCheck?> _readBack(
    Nip01Event message,
    RelayUrl relay,
    NostrSigner recipient,
  ) async {
    final req = reqs.req(
      relays: {
        relay: [
          Filter(
            kinds: [GiftWrap.kGiftWrapEventKind],
            pTags: [recipient.publicKey],
          ),
        ],
      },
      // a relay may say it took the message before it can serve it
      closeOnEose: false,
      auth: AuthPolicy.allow(recipient),
      timeout: timeout,
    );
    await for (final received in req.events) {
      if (received.event.id == message.id) return null;
    }
    final outcome = (await req.done)[relay];
    return switch (outcome?.status) {
      RelayRequestStatus.closed => _refusal(
        MessageRelayVerdict.membersOnly,
        outcome?.message ?? '',
      ),
      RelayRequestStatus.eose ||
      RelayRequestStatus.timedOut => _verdict(MessageRelayVerdict.withholds),
      _ => _verdict(MessageRelayVerdict.unknown),
    };
  }

  /// Null when [relay] shows [message] to nobody else than its recipient.
  Future<MessageRelayCheck?> _leak(
    Nip01Event message,
    RelayUrl relay,
    NostrSigner outsider,
  ) async {
    final toAnyone = await _shows(message, relay, const AuthPolicy.never());
    if (toAnyone == true) return _verdict(MessageRelayVerdict.exposes);

    // first, for a relay that hides messages without asking who reads
    await relayManager.openConnectionAs(relay, outsider);
    await relayManager.authenticateConnection(_connectionOf(outsider, relay));
    final toOutsider = await _shows(
      message,
      relay,
      AuthPolicy.require(outsider),
    );
    if (toOutsider == true) return _verdict(MessageRelayVerdict.exposes);
    return toAnyone == null || toOutsider == null
        ? _verdict(MessageRelayVerdict.unknown)
        : null;
  }

  /// Whether [relay] shows [message], or one to someone else, to who [auth]
  /// says. Null when it did not answer.
  Future<bool?> _shows(
    Nip01Event message,
    RelayUrl relay,
    AuthPolicy auth,
  ) async {
    const kinds = [GiftWrap.kGiftWrapEventKind];
    final recipients = message.getTags('p');
    final at = message.createdAt;
    // a relay may guard one way to ask and forget another
    final answers = await Future.wait([
      for (final filter in [
        Filter(kinds: kinds, pTags: recipients, since: at, until: at),
        Filter(pTags: recipients, since: at, until: at),
        Filter(kinds: kinds, since: at, until: at),
      ])
        _givesAny(filter, relay, auth),
    ]);
    if (answers.contains(true)) return true;
    return answers.contains(null) ? null : false;
  }

  Future<bool?> _givesAny(
    Filter filter,
    RelayUrl relay,
    AuthPolicy auth,
  ) async {
    final req = reqs.req(
      relays: {
        relay: [filter],
      },
      auth: auth,
      timeout: timeout,
    );
    await for (final received in req.events) {
      if (received.event.kind == GiftWrap.kGiftWrapEventKind) return true;
    }
    return switch ((await req.done)[relay]?.status) {
      RelayRequestStatus.eose || RelayRequestStatus.closed => false,
      _ => null,
    };
  }

  static RelayConnectionKey _connectionOf(NostrSigner signer, RelayUrl relay) =>
      RelayConnectionKey.authenticated(relay, signer.publicKey);

  static MessageRelayCheck _verdict(
    MessageRelayVerdict verdict, [
    String detail = '',
  ]) => (verdict: verdict, detail: detail, refusesCalls: false);

  /// [verdict], unless [message] only says that the relay failed this time.
  static MessageRelayCheck _refusal(
    MessageRelayVerdict verdict,
    String message,
  ) => _verdict(
    message.startsWith('rate-limited:') || message.startsWith('error:')
        ? MessageRelayVerdict.unknown
        : verdict,
    message,
  );
}
