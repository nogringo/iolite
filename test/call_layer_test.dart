import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/calls/call_link.dart';
import 'package:iolite/src/calls/call_signals.dart';
import 'package:iolite/src/calls/calls.dart';
import 'package:iolite/src/ui/call_layer.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_call_link.dart';
import 'fake_calls.dart';

void main() {
  late FakeCallChat chat;
  late FakeCallLinks links;
  late Calls calls;
  late bool mayLeave;
  late int taps;

  Future<void> show(
    WidgetTester tester, {
    Size size = const Size(360, 640),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    chat = FakeCallChat();
    links = FakeCallLinks();
    calls = fakeCallsOf(chat, links);
    addTearDown(calls.dispose);
    mayLeave = true;
    taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        // as in the app, above the Navigator
        builder: (context, child) => CallLayer(
          calls: calls,
          profiles: NamedAll('Alice'),
          hasSeveralIdentities: () => true,
          onAnswer: (call, {required withCamera}) =>
              calls.accept(call, withCamera: withCamera),
          mayLeave: () async => mayLeave,
          isPhone: true,
          child: child!,
        ),
        home: Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => taps++,
              child: const Text('messages'),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> offer(
    WidgetTester tester, {
    String callId = 'one',
    bool isVideo = false,
  }) async {
    await tester.runAsync(
      () => tellFrom(
        chat,
        calls,
        CallSignalKind.offer,
        callId: callId,
        isVideo: isVideo,
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The call was made out of the time of the test, and goes on in both.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
  }

  Future<void> press(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await settle(tester);
  }

  /// The end stays for a while on the screen.
  Future<void> end(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 13));
    await tester.pump();
  }

  testWidgets('a call covers the app until it is over', (tester) async {
    await show(tester);
    await tester.tap(find.text('messages'));
    expect(taps, 1);

    await offer(tester);
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Voice call'), findsOneWidget);
    expect(find.text('For Alice'), findsOneWidget);
    expect(find.text('Without camera'), findsNothing);
    await tester.tapAt(tester.getCenter(find.text('messages')));
    expect(taps, 1, reason: 'the messages cannot be reached');

    await press(tester, find.text('Answer'));
    expect(find.text('0:00'), findsOneWidget);
    expect(links.last.hasCamera, isFalse);

    await press(tester, find.text('Hang up'));
    expect(find.text('Call ended'), findsOneWidget);
    await end(tester);
    expect(find.text('Call ended'), findsNothing);
    await tester.tap(find.text('messages'));
    expect(taps, 2);
  });

  testWidgets('a call shows the name the user gave who makes it', (
    tester,
  ) async {
    await show(tester);
    chat.friendName = 'Mum';
    await offer(tester);
    expect(find.text('Mum'), findsOneWidget);
    expect(find.text('Alice'), findsNothing);
    expect(find.text('For Alice'), findsOneWidget);
    await press(tester, find.text('Answer'));
    await press(tester, find.text('Hang up'));
    await end(tester);
  });

  testWidgets('a video call can be answered without the camera', (
    tester,
  ) async {
    await show(tester);
    await offer(tester, isVideo: true);
    await press(tester, find.text('Without camera'));
    expect(links.last.hasCamera, isFalse);

    await press(tester, find.text('Camera'));
    expect(links.last.hasCamera, isTrue);
    expect(find.text('Turn'), findsOneWidget);
    await press(tester, find.text('Microphone'));
    expect(links.last.microphone, isFalse);
    expect(tester.takeException(), isNull, reason: 'five actions fit');
    await press(tester, find.text('Hang up'));
    await end(tester);
  });

  testWidgets('the user can read their messages during a call', (tester) async {
    await show(tester);
    await offer(tester);
    await press(tester, find.text('Answer'));

    // over the lock screen
    mayLeave = false;
    await press(tester, find.bySemanticsLabel('Back to the messages'));
    expect(find.text('Hang up'), findsOneWidget);

    mayLeave = true;
    await press(tester, find.bySemanticsLabel('Back to the messages'));
    expect(find.text('Hang up'), findsNothing);
    expect(find.bySemanticsLabel('Hang up'), findsOneWidget);
    await tester.tap(find.text('messages'));
    expect(taps, 1);

    await press(tester, find.text('Alice'));
    expect(find.text('Hang up'), findsOneWidget);
    await press(tester, find.text('Hang up'));
    await end(tester);
  });

  testWidgets('it says why a call failed', (tester) async {
    await show(tester);
    links.microphoneWorks = false;
    await offer(tester);
    await press(tester, find.text('Answer'));
    expect(find.textContaining('no access to the microphone'), findsOneWidget);
    await press(tester, find.text('Close'));
    expect(find.text('messages').hitTestable(), findsOneWidget);
    await end(tester);
  });

  testWidgets('it says when a VPN is in the way', (tester) async {
    await show(tester);
    links
      ..isOnVpn = true
      ..connects = false;
    await offer(tester);
    await press(tester, find.text('Answer'));
    links.last.onState(CallLinkState.lost);
    await settle(tester);
    expect(find.textContaining('did not get through your VPN'), findsOneWidget);
    await press(tester, find.text('Close'));
    await end(tester);

    links.isExposed = true;
    await offer(tester, callId: 'two');
    await press(tester, find.text('Answer'));
    expect(find.textContaining('goes around your VPN'), findsOneWidget);
    await press(tester, find.text('Close'));
    await end(tester);

    links
      ..isExposed = false
      ..hidesAddress = true;
    await offer(tester, callId: 'three');
    await press(tester, find.text('Answer'));
    expect(find.textContaining('with your IP address hidden'), findsOneWidget);
    await press(tester, find.text('Close'));
    await end(tester);
  });
}
