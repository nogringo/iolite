import 'dart:async';
import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/calls/call_signals.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/config.dart';
import 'package:iolite/src/link_previews.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/message_relay_checks.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/relay_repair.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/keys_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/relay_tile.dart';
import 'package:material_ui/material_ui.dart';

import 'local_chat.dart';
import 'local_only.dart';

class _Services implements Services {
  @override
  final LinkPreviews? linkPreviews = null;

  @override
  final Profiles profiles = Profiles(NoProfile());

  @override
  final FakeRelayInfo relayInfo = FakeRelayInfo();

  @override
  final RelayManager relayManager = RelayManager(
    nostrTransportFactory: webSocketTransportFactory(),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Checks extends MessageRelayChecks {
  /// Those that did not end, forgotten ones included: they use the relays.
  final running = <Future<MessageRelayCheck>>{};

  _Checks({
    required super.relayManager,
    required super.reqs,
    required super.publishes,
    required super.signerFactory,
    required super.identity,
    required super.onSendToIdentity,
    super.timeout,
  });

  @override
  Future<MessageRelayCheck> check(RelayUrl relay) {
    final check = super.check(relay);
    running.add(check);
    check.whenComplete(() => running.remove(check)).ignore();
    return check;
  }
}

class _Session extends Session {
  _Session(super.services, super.account);

  @override
  _Checks get messageRelayChecks => _checks;

  /// What the repair puts in the place of a relay.
  final offered = <String>[];

  @override
  RelayRepair get relayRepair => _repair;

  late final _repair = RelayRepair(
    this,
    forMessages: (recommended: offered, others: const []),
  );

  late final _checks = _Checks(
    relayManager: services.relayManager,
    reqs: RelayReqs(
      relayManager: services.relayManager,
      eventVerifier: Bip340EventVerifier(),
    ),
    publishes: RelayPublishes(relayManager: services.relayManager),
    signerFactory: const Bip340SignerFactory(),
    identity: pubkey,
    onSendToIdentity: (eventId) async => chat?.ignore(eventId),
    // of the test clock, which runs far ahead of the relays
    timeout: const Duration(minutes: 1),
  );
}

/// Has [relay] serve each reader the messages sent to them alone.
void _guard(MockRelay relay) => relay
  ..challengeOnConnect = true
  ..onMessage = (client, message) {
    if (message.first != 'REQ') return false;
    final reader = client.authenticatedAs;
    final pTags = Filter.fromJson(message[2] as Map).pTags;
    if (reader != null && pTags != null && pTags.every((p) => p == reader)) {
      return false;
    }
    client.send(['CLOSED', message[1], 'auth-required: these are not yours']);
    return true;
  };

void main() {
  late MockRelay data, safe, open;
  late ChatService chat;
  late Future<void> Function() closeChat;
  late _Session session;

  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(done(), isTrue);
  }

  Future<void> show(
    WidgetTester tester,
    Widget Function() screen, {
    required List<MockRelay> on,
  }) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // the relays are on this machine: a widget test refuses every connection
    HttpOverrides.global = LocalOnly();
    FlutterSecureStorage.setMockInitialValues({});
    for (final relay in [data, safe, open]) {
      await tester.runAsync(relay.start);
    }
    (chat, closeChat) = (await tester.runAsync(() => openChat(data)))!;
    await tester.runAsync(
      () => chat.publishDmRelays([for (final relay in on) relay.url]),
    );
    session = _Session(_Services(), chat.identity)
      ..chat = chat
      ..dataSigners = chat.dataSigners;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: screen(),
      ),
    );
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await until(tester, () => session.messageRelayChecks.running.isEmpty);
    var closed = false;
    unawaited(closeChat().whenComplete(() => closed = true));
    await until(tester, () => closed);
    await tester.runAsync(session.services.relayManager.dispose);
    for (final relay in [data, safe, open]) {
      await tester.runAsync(relay.stop);
    }
    await letSocketsClose(tester);
  }

  setUp(() {
    data = MockRelay();
    safe = MockRelay();
    open = MockRelay();
    _guard(safe);
  });

  /// Shows the relays, folded under what they do for the messages.
  Future<void> unfold(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(ListTile, 'Receiving messages'));
    await tester.pump();
  }

  final missing = find.text('You may not receive some messages.');
  final protects = find.text('Protects your messages');
  final allProtect = find.text('1 relay that protects your messages');
  final exposes = find.textContaining('Lets anyone see');
  final tryAgain = find.widgetWithText(TextButton, 'Try again');

  testWidgets('each message relay says what it does with the messages', (
    tester,
  ) async {
    await show(tester, () => KeysScreen(session: session), on: [safe, open]);
    await until(
      tester,
      () => find.text('1 relay to review').evaluate().isNotEmpty,
    );
    await unfold(tester);
    expect(protects, findsOneWidget);
    expect(exposes, findsOneWidget);
    // asking again would change nothing
    expect(tryAgain, findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('a message relay that takes no calls says so', (tester) async {
    final guarded = safe.onMessage!;
    safe.onMessage = (client, message) {
      if (message case ['EVENT', {'kind': kCallWrapKind, 'id': final id}]) {
        client.send(['OK', id, false, 'blocked: kind 1059 only']);
        return true;
      }
      return guarded(client, message);
    };
    await show(tester, () => KeysScreen(session: session), on: [safe]);
    await until(
      tester,
      () => find.text('1 relay to review').evaluate().isNotEmpty,
    );
    await unfold(tester);
    expect(
      find.text('Protects your messages, but takes no calls'),
      findsOneWidget,
    );
    expect(tryAgain, findsNothing);
    await close(tester);
  });

  testWidgets('a relay that shows the messages is added only once the user '
      'saw that', (tester) async {
    await show(tester, () => KeysScreen(session: session), on: [safe]);
    await until(tester, () => allProtect.evaluate().isNotEmpty);
    await unfold(tester);
    expect(protects, findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Edit').first);
    await tester.pump();
    await tester.enterText(find.byType(TextField), open.url);
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save relays'));
    final saveAnyway = find.widgetWithText(FilledButton, 'Save anyway');
    await until(tester, () => saveAnyway.evaluate().isNotEmpty);
    expect(exposes, findsOneWidget);
    expect(chat.identityRelays, [safe.url]);

    await tester.tap(saveAnyway);
    await until(tester, () => saveAnyway.evaluate().isEmpty);
    expect(chat.identityRelays, [safe.url, open.url]);
    await until(tester, () => exposes.evaluate().isNotEmpty);
    // the screen shows what the dialog found
    expect(open.received('EVENT').where(_isTest), hasLength(1));
    await close(tester);
  });

  testWidgets('a relay that does not serve the identity shows on both screens, '
      'until it does', (tester) async {
    safe.onMessage = null;
    safe.closeRequestsWith = 'restricted: members only';
    await show(
      tester,
      () => HomeScreen(session: session, links: NostrLinks()),
      on: [safe],
    );
    await until(tester, () => missing.evaluate().isNotEmpty);

    await tester.tap(find.text('Details'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final refusal = find.text('Does not give you your messages: members only');
    expect(refusal, findsOneWidget);
    await until(tester, () => tryAgain.evaluate().isNotEmpty);

    // the relay is replaced from its row: the dialog opens with it removed
    await tester.tap(find.widgetWithText(TextButton, 'Replace'));
    await tester.pump();
    expect(find.byTooltip('Remove ${safe.url}'), findsNothing);
    expect(find.text('Keep at least one relay.'), findsOneWidget);
    // whoever knows no other relay is offered some, and more once they ask:
    // the others hear nothing from this device before
    final asked = (session.services.relayInfo as FakeRelayInfo).asked;
    for (final relay in defaultMessageRelays) {
      expect(find.byTooltip('Add ${shownRelay(relay)}'), findsOneWidget);
    }
    expect(asked.toSet().intersection(otherMessageRelays.toSet()), isEmpty);
    await tester.tap(find.text('Other relays that protect your messages'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    for (final relay in otherMessageRelays) {
      expect(find.byTooltip('Add ${shownRelay(relay)}'), findsOneWidget);
    }
    expect(asked, containsAll(otherMessageRelays));
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pump();
    expect(chat.identityRelays, [safe.url]);

    safe.closeRequestsWith = null;
    _guard(safe);
    await tester.tap(tryAgain);
    await until(tester, () => protects.evaluate().isNotEmpty);
    expect(refusal, findsNothing);
    expect(chat.messageRelayRefusals, isEmpty);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('a check that ends after the user tried again changes nothing', (
    tester,
  ) async {
    final held = <void Function()>[];
    safe.onMessage = (client, message) {
      if (message.first != 'REQ') return false;
      void close(String reason) => client.send(['CLOSED', message[1], reason]);
      switch (client.authenticatedAs) {
        case null:
          close('auth-required: these are not yours');
        case final reader when reader == chat.me:
          close('restricted: members only');
        default:
          held.add(() => close('error: too busy'));
      }
      return true;
    };
    await show(tester, () => KeysScreen(session: session), on: [safe]);
    await until(tester, () => chat.messageRelayRefusals.isNotEmpty);
    await until(tester, () => held.isNotEmpty);
    await unfold(tester);

    _guard(safe);
    await tester.tap(tryAgain);
    await until(tester, () => protects.evaluate().isNotEmpty);
    final running = session.messageRelayChecks.running;
    expect(running, hasLength(1));

    for (final answer in held) {
      answer();
    }
    await until(tester, () => running.isEmpty);
    await tester.pump();
    expect(protects, findsOneWidget);
    await close(tester);
  });

  testWidgets('one press replaces a relay that does not serve the identity by '
      'one that protects the messages', (tester) async {
    safe.onMessage = null;
    safe.closeRequestsWith = 'restricted: members only';
    await show(
      tester,
      () => HomeScreen(session: session, links: NostrLinks()),
      on: [safe],
    );
    await until(tester, () => missing.evaluate().isNotEmpty);

    // it shows the messages to anyone
    session.offered.add(open.url);
    await tester.tap(find.text('Repair'));
    await tester.pump();
    expect(find.text('Repairing'), findsOneWidget);
    final failed = find.textContaining('could not repair');
    await until(tester, () => failed.evaluate().isNotEmpty);
    expect(chat.identityRelays, [safe.url]);

    _guard(open);
    session.messageRelayChecks.forget();
    // this one has the data of the data keys
    session.offered.insert(0, data.url);
    await tester.tap(find.text('Repair'));
    await until(tester, () => chat.identityRelays.single == open.url);
    await until(tester, () => missing.evaluate().isEmpty);
    expect(failed, findsNothing);
    expect(find.text('Repair'), findsNothing);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('one press replaces a relay that is gone', (tester) async {
    await show(
      tester,
      () => HomeScreen(session: session, links: NostrLinks()),
      on: [safe, open],
    );
    await until(tester, () => chat.servesIdentity(open.url));
    expect(missing, findsNothing);
    await tester.runAsync(() async {
      await open.stop();
      // or the connection would be given up only after an hour
      await chat.relayManager.closeConnectionsTo(open.url);
      final waited = Stopwatch()..start();
      while (chat.goneMessageRelays.isEmpty && waited.elapsed.inSeconds < 15) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    await until(tester, () => missing.evaluate().isNotEmpty);
    expect(chat.goneMessageRelays, {open.url});

    final other = MockRelay();
    _guard(other);
    await tester.runAsync(other.start);
    session.offered.add(other.url);
    await tester.tap(find.text('Repair'));
    await until(
      tester,
      () => listEquals(chat.identityRelays, [safe.url, other.url]),
    );
    await until(tester, () => missing.evaluate().isEmpty);
    expect(find.text('Repair'), findsNothing);
    expect(tester.takeException(), isNull);
    await close(tester);
    await tester.runAsync(other.stop);
  });

  testWidgets('a relay that holds the data of the user is not offered', (
    tester,
  ) async {
    await show(tester, () => KeysScreen(session: session), on: [safe]);
    await until(tester, () => allProtect.evaluate().isNotEmpty);
    await unfold(tester);
    expect(protects, findsOneWidget);
    final [holder, other, ...] = otherMessageRelays;
    final before = chat.dataRelays;
    chat.outbox.relays = [...before, RelayUrl.parse(holder)];

    await tester.tap(find.widgetWithText(TextButton, 'Edit').first);
    await tester.pump();
    await tester.tap(find.text('Other relays that protect your messages'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byTooltip('Add ${shownRelay(other)}'), findsOneWidget);
    expect(find.byTooltip('Add ${shownRelay(holder)}'), findsNothing);

    chat.outbox.relays = before;
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pump(const Duration(seconds: 1));
    await close(tester);
  });

  testWidgets('a relay added from the end of the dialog is scrolled to', (
    tester,
  ) async {
    await show(tester, () => KeysScreen(session: session), on: [safe]);
    await until(tester, () => allProtect.evaluate().isNotEmpty);
    await unfold(tester);
    expect(protects, findsOneWidget);
    tester.view.physicalSize = const Size(400, 600);
    await tester.pump();

    final edit = find.widgetWithText(TextButton, 'Edit');
    await tester.ensureVisible(edit);
    await tester.pump();
    await tester.tap(edit);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final others = find.text('Other relays that protect your messages');
    await tester.ensureVisible(others);
    await tester.pump();
    await tester.tap(others);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final last = shownRelay(otherMessageRelays.last);
    await tester.ensureVisible(find.byTooltip('Add $last'));
    await tester.pump();
    final remove = find.byTooltip('Remove $last');
    await tester.tap(find.byTooltip('Add $last'));
    await tester.pump();
    expect(remove.hitTestable(), findsNothing);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(remove.hitTestable(), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pump(const Duration(seconds: 1));
    await close(tester);
  });

  testWidgets('a relay for its members is fine for one of them', (
    tester,
  ) async {
    _guard(safe);
    final guarded = safe.onMessage!;
    safe.onMessage = (client, message) {
      if (message.first == 'REQ' &&
          client.authenticatedAs != null &&
          client.authenticatedAs != chat.me) {
        client.send(['CLOSED', message[1], 'restricted: members only']);
        return true;
      }
      return guarded(client, message);
    };
    await show(tester, () => KeysScreen(session: session), on: [safe]);
    await until(tester, () => allProtect.evaluate().isNotEmpty);
    await unfold(tester);
    expect(protects, findsOneWidget);
    expect(find.textContaining('members only'), findsNothing);
    expect(
      (await tester.runAsync(() => session.messageRelayChecks.check(safe.url)))!
          .verdict,
      MessageRelayVerdict.membersOnly,
    );
    await close(tester);
  });
}

bool _isTest(List<dynamic> message) => (message[1] as Map)['kind'] == 1059;
