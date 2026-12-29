import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';

import 'src/calls/webrtc_link.dart';
import 'src/config.dart';
import 'src/data_keys/data_key_list.dart';
import 'src/desktop_tray.dart';
import 'src/self_list.dart';
import 'src/services.dart';
import 'src/ui/call_layer.dart';
import 'src/ui/data_relays_screen.dart';
import 'src/ui/form_widgets.dart';
import 'src/ui/home_screen.dart';
import 'src/ui/identity_menu.dart';
import 'src/ui/keyring_screen.dart';
import 'src/ui/l10n.dart';
import 'src/ui/login_screen.dart';
import 'src/ui/pending_requests.dart';
import 'src/ui/playable_media.dart';
import 'src/ui/setup_screen.dart';
import 'src/ui/theme.dart';
import 'src/ui/window_header.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // before the stores open: a second launch only shows the window of the first
  final tray = await DesktopTray.start(args);
  if (tray != null) _label(tray, null);
  unawaited(deleteMediaLeftovers());
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.linux) {
    await untilKeyringOpens();
  }
  final services = await Services.create();
  if (tray != null) _follow(tray, services);
  await _untilShown();
  services.show();
  runApp(IoliteApp(services: services));
  // off by default on the web, where a screen reader would find nothing
  if (kIsWeb) SemanticsBinding.instance.ensureSemantics();
}

void _follow(DesktopTray tray, Services services) {
  void label() => _label(tray, services.language.value);

  label();
  services.language.addListener(label);
  // a tap on a notification
  services.toOpen.addListener(() {
    if (services.toOpen.value != null) tray.showWindow();
  });
}

void _label(DesktopTray tray, Locale? language) {
  final l10n = lookupAppLocalizations(
    language ??
        basicLocaleListResolution(
          WidgetsBinding.instance.platformDispatcher.locales,
          AppLocalizations.supportedLocales,
        ),
  );
  tray.labels = (
    open: l10n.trayOpen,
    startAtLogin: l10n.trayStartAtLogin,
    quit: l10n.trayQuit,
  );
}

/// On Android, a push starts the app without a screen, and on iOS a call does.
Future<void> _untilShown() async {
  final mayBeHidden = switch (defaultTargetPlatform) {
    TargetPlatform.android || TargetPlatform.iOS => true,
    _ => false,
  };
  if (kIsWeb || !mayBeHidden) return;
  bool isShown() => switch (WidgetsBinding.instance.lifecycleState) {
    null || AppLifecycleState.detached => false,
    _ => true,
  };
  if (isShown()) return;
  final shown = Completer<void>();
  final listener = AppLifecycleListener(
    onStateChange: (_) {
      if (isShown() && !shown.isCompleted) shown.complete();
    },
  );
  await shown.future;
  listener.dispose();
}

class IoliteApp extends StatelessWidget {
  final Services services;

  const IoliteApp({super.key, required this.services});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: services.language,
    builder: (context, locale, _) => MaterialApp(
      title: appName,
      debugShowCheckedModeBanner: false,
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: IoliteTheme.light,
      darkTheme: IoliteTheme.dark,
      builder: (context, child) => WindowFrame(
        child: PendingRequests(
          services: services,
          child: CallLayer(
            calls: services.calls,
            profiles: services.profiles,
            hasSeveralIdentities: () => services.identities.length > 1,
            onAnswer: (call, {required withCamera}) =>
                unawaited(services.answer(call, withCamera: withCamera)),
            mayLeave: () async => await services.systemCalls?.unlock() ?? true,
            isPhone: WebRtcLink.hasEarpiece,
            child: child ?? const SizedBox.shrink(),
          ),
        ),
      ),
      home: _Root(services: services),
    ),
  );
}

class _Root extends StatelessWidget {
  final Services services;

  const _Root({required this.services});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: services.session,
    builder: (context, session, _) {
      if (session == null) return LoginScreen(services: services);
      return ListenableBuilder(
        // the screens of one identity keep nothing for the next
        key: ObjectKey(session),
        listenable: session,
        builder: (context, _) => switch (session.status) {
          SessionStatus.loading => Scaffold(
            appBar: WindowHeader(
              child: AppBar(actions: [IdentityMenu(session: session)]),
            ),
            body: Center(
              child: CircularProgressIndicator(
                semanticsLabel: context.l10n.loading,
              ),
            ),
          ),
          SessionStatus.unknown => _Message(
            session: session,
            title: context.l10n.dataKeysUnreadable,
            body: _problemText(context.l10n, session.problem),
            details: _detailsOf(context.l10n, session.problem),
            onRetry: session.refresh,
          ),
          SessionStatus.needsDataKey => SetupScreen(session: session),
          SessionStatus.needsDataRelays => DataRelaysScreen(session: session),
          SessionStatus.ready => HomeScreen(
            session: session,
            links: services.links,
            shares: services.shares,
            push: services.push,
            toOpen: services.toOpen,
            calls: services.calls,
            allowlist: services.allowlist,
            updates: services.updates,
          ),
        },
      );
    },
  );
}

String _problemText(
  AppLocalizations l10n,
  SelfListUnknown<DataKeyList>? unknown,
) => switch (unknown) {
  null => '',
  SelfListUnknown(:final problem, :final detail) => switch (problem) {
    SelfListProblem.relaysNotRead => l10n.checkConnection,
    SelfListProblem.notDecrypted => l10n.listNotDecrypted(detail),
    SelfListProblem.malformed => l10n.listMalformed(detail),
  },
};

String? _detailsOf(
  AppLocalizations l10n,
  SelfListUnknown<DataKeyList>? unknown,
) => switch (unknown) {
  SelfListUnknown(problem: SelfListProblem.relaysNotRead, :final detail) =>
    l10n.relaysNotRead(detail),
  _ => null,
};

class _Message extends StatelessWidget {
  final Session session;
  final String title;
  final String body;
  final String? details;
  final VoidCallback? onRetry;

  const _Message({
    required this.session,
    required this.title,
    required this.body,
    this.details,
    this.onRetry,
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: WindowHeader(
      child: AppBar(actions: [IdentityMenu(session: session)]),
    ),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              const SizedBox(height: 8),
              Text(body),
              if (details case final details?) Details(details),
              const SizedBox(height: 24),
              if (onRetry != null)
                FilledButton(
                  onPressed: onRetry,
                  child: Text(context.l10n.tryAgain),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}
