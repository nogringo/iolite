import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip11/dostr_nip11.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/profile_widgets.dart';
import 'package:iolite/src/ui/relay_tile.dart';
import 'package:material_ui/material_ui.dart';

import 'local_chat.dart';

const _relay = 'wss://relay.example.com';
const _shown = 'relay.example.com';
const _operator =
    '25c75b8453b318c591ac8a09455fcdf96d9582d1636e4c0df87c5d43963f26d4';

class _Services implements Services {
  @override
  final Profiles profiles = Profiles(NoProfile())
    ..show(
      Nip01Event(
        pubkey: _operator,
        kind: 0,
        tags: const [],
        content: '{"name":"Alice"}',
      ),
    );

  @override
  final RelayInfoRepository relayInfo;

  _Services(this.relayInfo);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Unreachable implements RelayInfoRepository {
  @override
  Future<RelayInfo?> getRelayInfo(String url) async =>
      throw Exception('no network');
}

void main() {
  Future<void> show(
    WidgetTester tester,
    RelayInfoRepository infos, {
    String relay = _relay,
    bool detailed = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: RelayTile(
            services: _Services(infos),
            relay: relay,
            detailed: detailed,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  final full = RelayInfo(
    name: 'Example',
    description: 'For the\n  examples.',
    icon: 'https://relay.example.com/icon.png',
    pubkey: _operator,
  );

  testWidgets('a relay shows its name, its description and who runs it, next '
      'to its address', (tester) async {
    await show(tester, FakeRelayInfo({_relay: full}));
    expect(find.text('Example'), findsOneWidget);
    expect(find.text(_shown), findsOneWidget);
    expect(find.text('For the examples.'), findsOneWidget);
    expect(find.text('Says it is run by Alice'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('or only what tells it from another', (tester) async {
    await show(tester, FakeRelayInfo({_relay: full}), detailed: false);
    expect(find.text('Example'), findsOneWidget);
    expect(find.text(_shown), findsOneWidget);
    expect(find.text('For the examples.'), findsNothing);
    expect(find.byType(Avatar), findsNothing);
  });

  testWidgets('one that says nothing, or does not answer, shows its address', (
    tester,
  ) async {
    for (final infos in [FakeRelayInfo(), _Unreachable()]) {
      await show(tester, infos);
      expect(find.byType(Text), findsOneWidget);
      expect(find.text(_shown), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('an address alone sits at the middle of the icon', (
    tester,
  ) async {
    await show(tester, FakeRelayInfo());
    expect(
      tester.getCenter(find.text(_shown)).dy,
      moreOrLessEquals(tester.getCenter(find.byType(Icon)).dy, epsilon: 0.5),
    );
  });

  testWidgets('a file server shows as the relay that runs at its address', (
    tester,
  ) async {
    final infos = FakeRelayInfo({_relay: full});
    Future<void> showServer(String server) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: FileServerTile(
              services: _Services(infos),
              server: server,
              relays: const [_relay],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    await showServer('https://$_shown');
    expect(find.text('Example'), findsOneWidget);
    expect(find.text(_shown), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);

    infos.asked.clear();
    for (final other in ['files.example.com', '$_shown:8443']) {
      await showServer('https://$other');
      expect(find.byType(Text), findsOneWidget);
      expect(find.text(other), findsOneWidget);
    }
    // iolite does not know whether a relay runs there
    expect(infos.asked, isEmpty);
  });

  testWidgets('one without encryption shows it', (tester) async {
    await show(tester, FakeRelayInfo(), relay: 'ws://relay.example.com');
    expect(find.text('ws://relay.example.com'), findsOneWidget);
  });

  testWidgets('what repeats or is not usable is left out', (tester) async {
    await show(
      tester,
      FakeRelayInfo({
        _relay: RelayInfo(
          name: 'relay.example.com',
          description: ' ',
          icon: 'http://relay.example.com/icon.png',
          pubkey: 'alice',
        ),
      }),
    );
    expect(find.byType(Text), findsOneWidget);
    expect(find.text(_shown), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(find.byType(Avatar), findsNothing);
  });

  testWidgets('a relay never shows the name of the one it replaces', (
    tester,
  ) async {
    final infos = FakeRelayInfo({_relay: full});
    await show(tester, infos);
    await show(tester, infos, relay: 'wss://other.example.com');
    expect(find.text('Example'), findsNothing);
  });
}
