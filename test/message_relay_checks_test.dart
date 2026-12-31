import 'dart:async';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_nip13/dostr_nip13.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/calls/call_signals.dart';
import 'package:iolite/src/message_relay_checks.dart';
import 'package:iolite/src/wrap_work.dart';

const _factory = Bip340SignerFactory();

void main() {
  late MockRelay relay;
  late RelayManager relayManager;
  late MessageRelayChecks checks;
  late String identity;

  /// The test messages sent to the identity, and whether the relay had them
  /// when iolite was told.
  late Map<String, bool> sentToIdentity;

  setUp(() async {
    relay = MockRelay();
    await relay.start();
    relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
      authCallbackTimeout: const Duration(seconds: 1),
    );
    identity = _factory.createWithNewKeyPair().publicKey;
    sentToIdentity = {};
    checks = MessageRelayChecks(
      relayManager: relayManager,
      reqs: RelayReqs(
        relayManager: relayManager,
        eventVerifier: Bip340EventVerifier(),
      ),
      publishes: RelayPublishes(relayManager: relayManager),
      signerFactory: _factory,
      identity: identity,
      onSendToIdentity: (eventId) async => sentToIdentity[eventId] = relay
          .receivedEvents
          .any((event) => event.id == eventId),
      timeout: const Duration(seconds: 2),
    );
  });

  tearDown(() async {
    await relayManager.dispose();
    await relay.stop();
  });

  Future<MessageRelayVerdict> verdict() async =>
      (await checks.check(relay.url)).verdict;

  String? recipientOf(List<dynamic> message) =>
      Nip01Event.fromJson(message[1] as Map).getFirstTag('p');

  /// Closes the REQs that [allows] turns down, for want of an identity.
  void guard(
    bool Function(Filter filter, String? reader) allows, {
    String reason = 'auth-required: these are not yours',
  }) {
    relay
      ..challengeOnConnect = true
      ..onMessage = (client, message) {
        if (message.first != 'REQ') return false;
        final filters = message.skip(2).map((json) => Filter.fromJson(json));
        if (filters.every((f) => allows(f, client.authenticatedAs))) {
          return false;
        }
        client.send(['CLOSED', message[1], reason]);
        return true;
      };
  }

  bool asksForItsOwn(Filter filter, String? reader) =>
      reader != null && (filter.pTags?.every((p) => p == reader) ?? false);

  test(
    'a relay that serves the recipient alone protects the messages',
    () async {
      guard(asksForItsOwn);
      expect(await verdict(), MessageRelayVerdict.protects);
      expect(sentToIdentity, isEmpty);

      // what it was sent looks like a message, and goes away
      final [sent, call] = relay.receivedEvents;
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      expect(sent.kind, GiftWrap.kGiftWrapEventKind);
      expect(sent.createdAt, lessThan(now - 172790));
      expect(
        int.parse(sent.getFirstTag('expiration')!),
        inInclusiveRange(now, now + 3600),
      );
      // then a step of a call, as recent as a real one
      expect(call.kind, kCallWrapKind);
      expect(call.getFirstTag('p'), sent.getFirstTag('p'));
      expect(call.createdAt, closeTo(now, 10));
      expect(call.pubkey, isNot(sent.pubkey));

      // throwaway keys alone met the relay, and their connections are closed
      final readers = {
        for (final message in relay.received('AUTH'))
          Nip01Event.fromJson(message[1] as Map).pubkey,
      };
      expect(readers, hasLength(2));
      expect(readers, isNot(contains(identity)));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(readers.map(relay.connectionsAuthenticatedAs), everyElement(0));
    },
  );

  test('a relay that wants proof of work takes the test message', () async {
    guard(asksForItsOwn);
    final answer = relay.onMessage!;
    relay.onMessage = (client, message) {
      if (message.first != 'EVENT') return answer(client, message);
      final event = Nip01Event.fromJson(message[1] as Map);
      if (Nip13.meetsMinimum(event, kWrapWork, requireCommitment: true)) {
        return false;
      }
      client.send(['OK', event.id, false, 'pow: 16 bits are required']);
      return true;
    };
    expect(await verdict(), MessageRelayVerdict.protects);
    expect(sentToIdentity, isEmpty);
  });

  group('a relay that takes the messages', () {
    /// Has the relay answer [reason] to a step of a call.
    void refuseCalls(String reason) {
      final answer = relay.onMessage!;
      relay.onMessage = (client, message) {
        if (message.first != 'EVENT' ||
            (message[1] as Map)['kind'] != kCallWrapKind) {
          return answer(client, message);
        }
        client.send(['OK', (message[1] as Map)['id'], false, reason]);
        return true;
      };
    }

    Future<(MessageRelayVerdict, bool)> found() async {
      final (:verdict, detail: _, :refusesCalls) = await checks.check(
        relay.url,
      );
      return (verdict, refusesCalls);
    }

    test('may take calls', () async {
      guard(asksForItsOwn);
      expect(await found(), (MessageRelayVerdict.protects, false));
    });

    test('may refuse them', () async {
      guard(asksForItsOwn);
      refuseCalls('blocked: kind 1059 only');
      expect(await found(), (MessageRelayVerdict.protects, true));
    });

    test('may refuse them, and serve its members only', () async {
      guard((_, _) => false, reason: 'restricted: members only');
      refuseCalls('blocked: kind 1059 only');
      expect(await found(), (MessageRelayVerdict.membersOnly, true));
    });

    test('may refuse them, and show the messages', () async {
      guard((_, _) => true);
      refuseCalls('blocked: kind 1059 only');
      expect(await found(), (MessageRelayVerdict.exposes, true));
    });

    test('takes them when it only says that nobody listens', () async {
      guard(asksForItsOwn);
      refuseCalls('mute: no one was listening for this');
      expect(await found(), (MessageRelayVerdict.protects, false));
    });

    test('refuses them for the identity when no other takes them', () async {
      guard(asksForItsOwn);
      expect(await checks.refuseCalls([relay.url]), isFalse);
      checks.forget();
      refuseCalls('blocked: kind 1059 only');
      expect(await checks.refuseCalls([relay.url]), isTrue);
      expect(await checks.refuseCalls([]), isFalse);

      final other = MockRelay();
      await other.start();
      addTearDown(other.stop);
      expect(await checks.refuseCalls([relay.url, other.url]), isFalse);
      checks.forget();
      await other.stop();
      expect(await checks.refuseCalls([relay.url, other.url]), isTrue);
      expect(await checks.refuseCalls([other.url]), isFalse);
    });

    test('does not refuse them for being busy', () async {
      guard(asksForItsOwn);
      refuseCalls('rate-limited: slow down');
      expect(await found(), (MessageRelayVerdict.protects, false));
    });
  });

  group('a relay exposes the messages when it shows them', () {
    test('to anyone', () async {
      expect(await verdict(), MessageRelayVerdict.exposes);
    });

    test('to anyone who authenticates', () async {
      relay.requireAuthForRequests = true;
      expect(await verdict(), MessageRelayVerdict.exposes);
    });

    test('to who does not name a recipient', () async {
      guard(
        (filter, reader) =>
            reader != null && (filter.pTags?.every((p) => p == reader) ?? true),
      );
      expect(await verdict(), MessageRelayVerdict.exposes);
    });

    test('to who authenticates before asking', () async {
      relay
        ..challengeOnConnect = true
        ..onMessage = (client, message) {
          if (message.first != 'REQ' || client.authenticatedAs != null) {
            return false;
          }
          final isForOne = Filter.fromJson(message[2]).pTags != null;
          client.send(
            isForOne
                ? ['CLOSED', message[1], 'auth-required: who are you?']
                : ['EOSE', message[1]],
          );
          return true;
        };
      expect(await verdict(), MessageRelayVerdict.exposes);
    });

    test('to who does not name their kind', () async {
      guard(
        (filter, reader) =>
            filter.kinds == null || asksForItsOwn(filter, reader),
      );
      expect(await verdict(), MessageRelayVerdict.exposes);
    });
  });

  test('a relay that hides the messages of others without a word protects '
      'them', () async {
    relay
      ..challengeOnConnect = true
      ..onMessage = (client, message) {
        if (message.first != 'REQ') return false;
        if (client.authenticatedAs == null) {
          client.send(['CLOSED', message[1], 'auth-required: who are you?']);
          return true;
        }
        final filter = Filter.fromJson(message[2]);
        if (asksForItsOwn(filter, client.authenticatedAs)) return false;
        client.send(['EOSE', message[1]]);
        return true;
      };
    expect(await verdict(), MessageRelayVerdict.protects);
  });

  group('a relay for those who chose it', () {
    /// As iolite-server does: a message needs a recipient whose kind 10050
    /// names the relay.
    void takesForWhoChose() {
      guard(asksForItsOwn);
      final readsAreGuarded = relay.onMessage!;
      relay.onMessage = (client, message) {
        if (message.first == 'EVENT') {
          final event = Nip01Event.fromJson(message[1] as Map);
          final isTaken =
              event.kind == 10050 ||
              relay.events.any(
                (held) =>
                    held.kind == 10050 &&
                    held.pubkey == event.getFirstTag('p') &&
                    held.getFirstTag('relay') == relay.url,
              );
          if (isTaken) return false;
          client.send(['OK', event.id, false, 'blocked: no inbox here']);
          return true;
        }
        return readsAreGuarded(client, message);
      };
    }

    test('protects the messages, and the identity is left alone', () async {
      takesForWhoChose();
      expect(await verdict(), MessageRelayVerdict.protects);
      expect(sentToIdentity, isEmpty);

      final list = relay.events.singleWhere((event) => event.kind == 10050);
      expect(list.pubkey, isNot(identity));
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      expect(
        int.parse(list.getFirstTag('expiration')!),
        inInclusiveRange(now, now + 3600),
      );
    });

    test('is found out when it shows them', () async {
      takesForWhoChose();
      final guarded = relay.onMessage!;
      relay.onMessage = (client, message) =>
          message.first == 'EVENT' && guarded(client, message);
      expect(await verdict(), MessageRelayVerdict.exposes);
    });
  });

  group('a relay for its members', () {
    test('that takes the messages of the identity protects them', () async {
      guard(asksForItsOwn);
      final readsAreGuarded = relay.onMessage!;
      relay.onMessage = (client, message) {
        if (message.first == 'EVENT' && recipientOf(message) != identity) {
          final id = (message[1] as Map)['id'];
          client.send(['OK', id, false, 'restricted: not a member']);
          return true;
        }
        return readsAreGuarded(client, message);
      };
      expect(await verdict(), MessageRelayVerdict.protects);
      // iolite knew of it first, so as not to have the identity open it
      expect(sentToIdentity, {relay.events.single.id: false});
    });

    test('is one when it takes the messages of anyone', () async {
      guard((_, _) => false, reason: 'restricted: members only');
      expect(await checks.check(relay.url), (
        verdict: MessageRelayVerdict.membersOnly,
        detail: 'restricted: members only',
        refusesCalls: false,
      ));
    });

    test('that takes nothing for the identity says why', () async {
      relay.rejectEventsWith = 'restricted: not a member';
      expect(await checks.check(relay.url), (
        verdict: MessageRelayVerdict.refuses,
        detail: 'restricted: not a member',
        refusesCalls: false,
      ));
      expect(sentToIdentity, hasLength(1));
    });
  });

  group('a relay that wants senders to authenticate', () {
    List<String> authenticated() => [
      for (final message in relay.received('AUTH'))
        Nip01Event.fromJson(message[1] as Map).pubkey,
    ];

    test('is fine when the random key of a message is enough', () async {
      guard(asksForItsOwn);
      relay.requireAuthForEvents = true;
      expect(await verdict(), MessageRelayVerdict.protects);
      final sender = relay.events.single.pubkey;
      expect(authenticated(), contains(sender));
      expect(authenticated(), isNot(contains(identity)));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(relay.connectionsAuthenticatedAs(sender), 0);
    });

    test('refuses them when it takes no random key', () async {
      relay
        ..requireAuthForEvents = true
        ..answerAuth = false;
      expect(await verdict(), MessageRelayVerdict.refusesAnonymous);
      expect(authenticated(), isNot(contains(identity)));
    });

    test('refuses them when it still asks who they are', () async {
      relay.onMessage = (client, message) {
        if (message.first != 'EVENT') return false;
        client.send([
          'OK',
          (message[1] as Map)['id'],
          false,
          'auth-required: not you',
        ]);
        return true;
      };
      relay.challengeOnConnect = true;
      expect(await verdict(), MessageRelayVerdict.refusesAnonymous);
      expect(authenticated(), isNot(contains(identity)));
    });
  });

  test(
    'a relay that takes a message and never serves it is found out',
    () async {
      relay.onMessage = (client, message) {
        if (message.first != 'REQ') return false;
        client.send(['EOSE', message[1]]);
        return true;
      };
      expect(await verdict(), MessageRelayVerdict.withholds);
    },
  );

  test('a verdict is kept until it is forgotten', () async {
    await Future.wait([verdict(), verdict()]);
    await verdict();
    // a message and a step of a call
    expect(relay.received('EVENT'), hasLength(2));
    checks.forget();
    await verdict();
    expect(relay.received('EVENT'), hasLength(4));
  });

  test('a forgotten check that gives no verdict leaves the next one', () async {
    final asked = Completer<void>();
    late void Function() answer;
    relay.onMessage = (client, message) {
      if (message.first != 'EVENT') return false;
      final id = (message[1] as Map)['id'];
      answer = () => client.send(['OK', id, false, 'error: too busy']);
      asked.complete();
      return true;
    };
    final forgotten = verdict();
    await asked.future;
    checks.forget();
    relay.onMessage = null;
    expect(await verdict(), MessageRelayVerdict.exposes);
    final sent = relay.received('EVENT').length;

    answer();
    expect(await forgotten, MessageRelayVerdict.unknown);
    expect(await verdict(), MessageRelayVerdict.exposes);
    expect(relay.received('EVENT'), hasLength(sent));
  });

  test('a relay that gave no verdict is asked again', () async {
    relay.rejectEventsWith = 'rate-limited: slow down';
    expect(await verdict(), MessageRelayVerdict.unknown);
    expect(sentToIdentity, isEmpty);

    relay.rejectEventsWith = null;
    await relay.stop();
    expect(await verdict(), MessageRelayVerdict.silent);

    await relay.start();
    expect(await verdict(), MessageRelayVerdict.exposes);
  });
}
