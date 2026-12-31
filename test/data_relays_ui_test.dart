import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_service.dart';
import 'package:iolite/src/config.dart';
import 'package:iolite/src/link_previews.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/message_relay_checks.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/relay_repair.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/ui/data_relays_screen.dart';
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

class _Session extends Session {
  final List<List<RelayUrl>> saved = [];
  Exception? failure;

  _Session(super.services, super.account);

  @override
  MessageRelayChecks get messageRelayChecks => NoDoubts(services.relayManager);

  @override
  RelayRepair get relayRepair => _repair;

  late final _repair = RelayRepair(
    this,
    forData: (recommended: const [], others: const []),
  );

  @override
  Future<void> setDataRelays(List<RelayUrl> relays) async {
    if (failure case final failure?) throw failure;
    saved.add(relays);
    if (status == SessionStatus.ready) chat!.setDataRelays(relays);
  }

  @override
  Future<void> confirmDataRelays() async {
    if (failure case final failure?) throw failure;
    relaysToConfirm = const [];
    notifyListeners();
  }
}

void main() {
  late MockRelay relay, other;
  late ChatService chat;
  late Future<void> Function() closeChat;
  late _Session session;

  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(seconds: 1));
    }
    expect(done(), isTrue);
  }

  Future<void> show(WidgetTester tester, Widget Function() screen) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // the relays are on this machine: a widget test refuses every connection
    HttpOverrides.global = LocalOnly();
    FlutterSecureStorage.setMockInitialValues({});
    relay = MockRelay();
    other = MockRelay();
    await tester.runAsync(relay.start);
    await tester.runAsync(other.start);
    (chat, closeChat) = (await tester.runAsync(() => openChat(relay)))!;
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
    var closed = false;
    unawaited(closeChat().whenComplete(() => closed = true));
    await until(tester, () => closed);
    await tester.runAsync(session.services.relayManager.dispose);
    await tester.runAsync(relay.stop);
    await tester.runAsync(other.stop);
    await letSocketsClose(tester);
  }

  testWidgets('without data relays the user takes the recommended ones '
      'at once', (tester) async {
    await show(tester, () => DataRelaysScreen(session: session));
    for (final relay in recommendedDataRelays) {
      expect(find.text(shownRelay(relay)), findsOneWidget);
    }
    final use = find.widgetWithText(FilledButton, 'Use these relays');

    session.failure = Exception('the signer said no');
    await tester.tap(use);
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('the signer said no'), findsOneWidget);
    expect(session.saved, isEmpty);

    session.failure = null;
    await tester.tap(use);
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('the signer said no'), findsNothing);
    expect(session.saved, [recommendedDataRelays]);
    await close(tester);
  });

  testWidgets('or picks others, with the recommended ones at hand', (
    tester,
  ) async {
    await show(tester, () => DataRelaysScreen(session: session));
    await tester.tap(find.text('Choose others'));
    await tester.pump();
    // nothing is in the list before the user puts it there
    expect(find.byTooltip(RegExp('^Remove ')), findsNothing);

    final [first, second, ...] = recommendedDataRelays;
    await tester.enterText(find.byType(TextField), relay.url);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.tap(find.byTooltip('Add ${shownRelay(first)}'));
    await tester.pump();
    expect(find.byTooltip('Add ${shownRelay(first)}'), findsNothing);
    expect(find.byTooltip('Remove ${shownRelay(first)}'), findsOneWidget);
    expect(find.byTooltip('Add ${shownRelay(second)}'), findsOneWidget);

    // taken off the list, it is offered again
    await tester.tap(find.byTooltip('Remove ${shownRelay(first)}'));
    await tester.pump();
    expect(find.byTooltip('Add ${shownRelay(first)}'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Save relays'));
    await until(tester, () => session.saved.isNotEmpty);
    expect(session.saved, [
      [relay.url],
    ]);
    await close(tester);
  });

  testWidgets('and more once they ask, but for those that have the messages', (
    tester,
  ) async {
    await show(tester, () => DataRelaysScreen(session: session));
    final [holder, ...others] = otherDataRelays;
    await tester.runAsync(
      () => chat.publishDmRelays([relay.url, RelayUrl.parse(holder)]),
    );
    final asked = (session.services.relayInfo as FakeRelayInfo).asked;

    await tester.tap(find.text('Choose others'));
    await tester.pump();
    expect(asked.toSet().intersection(otherDataRelays.toSet()), isEmpty);

    await tester.tap(find.text('Other relays that keep your data'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    for (final other in others) {
      expect(find.byTooltip('Add ${shownRelay(other)}'), findsOneWidget);
    }
    expect(find.byTooltip('Add ${shownRelay(holder)}'), findsNothing);
    expect(asked, isNot(contains(holder)));
    expect(tester.takeException(), isNull);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pump(const Duration(seconds: 1));
    await close(tester);
  });

  testWidgets('the user agrees before the address of their own relay is '
      'public, or picks others', (tester) async {
    await show(
      tester,
      () => ListenableBuilder(
        listenable: session,
        builder: (_, _) => HomeScreen(session: session, links: NostrLinks()),
      ),
    );
    final notice = find.textContaining('iolite needs your permission');
    expect(notice, findsNothing);
    other.rejectEventsWith = 'restricted: not a member';
    chat.setDataRelays([relay.url, other.url]);
    await tester.runAsync(() async {
      await chat.start();
      chat.setDraft('any', 'a draft');
    });
    await until(tester, () => chat.dataRelayRefusals.isNotEmpty);
    session
      ..relaysToConfirm = [relay.url]
      ..notifyListeners();
    await tester.pump();
    expect(notice, findsOneWidget);
    // it would publish the address
    expect(find.text('Repair'), findsNothing);

    Future<void> openDetails() async {
      await tester.tap(find.text('Details'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    final dialog = find.text('Make these addresses public?');
    await openDetails();
    expect(dialog, findsOneWidget);
    expect(find.text(shownRelay(relay.url)), findsOneWidget);
    expect(find.text(shownRelay(other.url)), findsNothing);
    await tester.tap(find.text('Later'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(dialog, findsNothing);
    expect(notice, findsOneWidget);

    await openDetails();
    await tester.tap(find.text('Choose others'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(dialog, findsNothing);
    expect(find.byTooltip('Remove ${shownRelay(relay.url)}'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    await openDetails();
    session.failure = Exception('the signer said no');
    await tester.tap(find.text('Make public'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('the signer said no'), findsOneWidget);
    expect(session.relaysToConfirm, isNotEmpty);

    session.failure = null;
    await tester.tap(find.text('Make public'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(dialog, findsNothing);
    expect(notice, findsNothing);
    expect(find.text('Repair'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('a relay that refuses the data key shows on both screens, '
      'until it takes it', (tester) async {
    await show(tester, () => HomeScreen(session: session, links: NostrLinks()));
    final notice = find.text('The copy of your messages is incomplete.');
    expect(notice, findsNothing);

    other.rejectEventsWith = 'restricted: not a member';
    await tester.runAsync(() async {
      await chat.start();
      chat.setDraft('any', 'a draft');
    });
    chat.setDataRelays([relay.url, other.url]);
    await until(tester, () => notice.evaluate().isNotEmpty);

    // another relay takes the data key, so iolite can do without this one
    expect(find.text('Repair'), findsOneWidget);
    await tester.tap(find.text('Details'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(KeysScreen), findsOneWidget);
    final refusal = find.text('Refuses your data key: not a member');
    expect(refusal, findsOneWidget);

    other.rejectEventsWith = null;
    await tester.tap(find.widgetWithText(TextButton, 'Try again'));
    await until(
      tester,
      () => refusal.evaluate().isEmpty && other.events.isNotEmpty,
    );
    expect(chat.dataRelayRefusals, isEmpty);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('a relay that loses the data shows on both screens, until it is '
      'tried again', (tester) async {
    await show(tester, () => HomeScreen(session: session, links: NostrLinks()));
    chat.setDataRelays([relay.url, other.url]);
    await tester.runAsync(() async {
      await chat.store.store.write(Tables.privateRelays, {
        'checks': jsonEncode({
          other.url: {'at': 0, 'given': [], 'hasLost': true, 'forgets': true},
        }),
      });
      await chat.start();
    });
    final notice = find.text('The copy of your messages is incomplete.');
    await until(tester, () => notice.evaluate().isNotEmpty);
    expect(find.text('Repair'), findsOneWidget);
    await tester.tap(find.text('Details'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final note = find.text('Does not keep your data');
    expect(note, findsOneWidget);
    expect(find.textContaining('This device still has it'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Replace'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Try again'));
    await until(tester, () => note.evaluate().isEmpty);
    expect(chat.forgetfulDataRelays, isEmpty);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('one press takes off a relay that refuses the data key, unless '
      'they all do', (tester) async {
    await show(tester, () => HomeScreen(session: session, links: NostrLinks()));
    session.status = SessionStatus.ready;
    final notice = find.text('The copy of your messages is incomplete.');
    final repair = find.text('Repair');
    other.rejectEventsWith = 'restricted: not a member';
    await tester.runAsync(() async {
      await chat.start();
      chat.setDraft('any', 'a draft');
    });
    // the only copy may be there
    chat.setDataRelays([other.url]);
    await until(tester, () => notice.evaluate().isNotEmpty);
    expect(repair, findsNothing);
    expect(find.text('Details'), findsOneWidget);

    chat.setDataRelays([relay.url, other.url]);
    await until(tester, () => repair.evaluate().isNotEmpty);
    session.failure = Exception('no network');
    await tester.tap(repair);
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('could not repair'), findsOneWidget);

    session.failure = null;
    await tester.tap(repair);
    await until(tester, () => session.saved.isNotEmpty);
    expect(session.saved, [
      [relay.url],
    ]);
    await until(tester, () => repair.evaluate().isEmpty);
    expect(notice, findsNothing);
    expect(tester.takeException(), isNull);
    await close(tester);
  });
}
