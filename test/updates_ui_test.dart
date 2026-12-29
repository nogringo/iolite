import 'dart:async';
import 'dart:io';

import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/link_previews.dart';
import 'package:iolite/src/links.dart';
import 'package:iolite/src/profiles.dart';
import 'package:iolite/src/services.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';
import 'package:iolite/src/ui/home_screen.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/theme.dart';
import 'package:iolite/src/updates.dart';
import 'package:material_ui/material_ui.dart';

import 'local_chat.dart';
import 'local_only.dart';

class _Services implements Services {
  @override
  final LinkPreviews? linkPreviews = null;

  @override
  final Profiles profiles = Profiles(NoProfile());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  /// The home screen, once [answer] said which version is the latest.
  Future<void> withHome(
    WidgetTester tester,
    String answer,
    Future<void> Function(Updates updates) body,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // the relay is on this machine: a widget test refuses every connection
    HttpOverrides.global = LocalOnly();
    FlutterSecureStorage.setMockInitialValues({});
    final relay = MockRelay();
    await tester.runAsync(relay.start);
    final (chat, close) = (await tester.runAsync(() => openChat(relay)))!;
    final store = SqliteLocalStore.inMemory();
    final updates = await Updates.load(
      store: store,
      client: MockClient((_) async => http.Response(answer, 200)),
      source: Uri.parse('https://releases.test/latest'),
      running: '2',
      package: '-macos.dmg',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: IoliteTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(
          session: Session(_Services(), chat.identity)..chat = chat,
          links: NostrLinks(),
          updates: updates,
        ),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('Dismiss'), findsNothing);
    await updates.keepUp();
    await tester.pump();

    await body(updates);

    await tester.pumpWidget(const SizedBox());
    var closed = false;
    unawaited(close().whenComplete(() => closed = true));
    for (var i = 0; i < 100 && !closed; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(seconds: 1));
    }
    expect(closed, isTrue);
    await tester.runAsync(relay.stop);
    await tester.runAsync(store.close);
    await letSocketsClose(tester);
  }

  testWidgets('a new version is a download away, until it is dismissed', (
    tester,
  ) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final opened = <Object?>[];
    var opens = true;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      opened.add((call.arguments as Map)['url']);
      return opens;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    const download = 'https://releases.test/iolite-3-macos.dmg';
    const answer =
        '{"tag_name":"v3","html_url":"https://releases.test/v3","assets":'
        '[{"name":"iolite-3-macos.dmg","browser_download_url":"$download"}]}';

    await withHome(tester, answer, (updates) async {
      expect(find.text('iolite 3 is out.'), findsOneWidget);
      await tester.tap(find.text('Download'));
      await tester.pump();
      expect(opened, [download]);
      expect(find.byType(SnackBar), findsNothing);

      opens = false;
      await tester.tap(find.text('Download'));
      await tester.pump();
      await tester.pump();
      expect(find.text('This link could not be opened.'), findsOneWidget);

      await tester.tap(find.byTooltip('Dismiss'));
      await tester.pump();
      expect(find.text('iolite 3 is out.'), findsNothing);
      expect(updates.offered, isNull);
    });
  });

  testWidgets('on the web, the page only has to load again', (tester) async {
    await withHome(tester, '{"build_number":"3"}', (_) async {
      expect(find.text('A new version of iolite is ready.'), findsOneWidget);
      expect(find.text('Reload'), findsOneWidget);
      expect(find.text('Download'), findsNothing);
    });
  });
}
