import 'package:material_ui/material_ui.dart';

import 'src/config.dart';
import 'src/services.dart';
import 'src/ui/home_screen.dart';
import 'src/ui/login_screen.dart';
import 'src/ui/pending_requests.dart';
import 'src/ui/setup_screen.dart';
import 'src/ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(IoliteApp(services: await Services.create()));
}

class IoliteApp extends StatelessWidget {
  final Services services;

  const IoliteApp({super.key, required this.services});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: appName,
    debugShowCheckedModeBanner: false,
    theme: IoliteTheme.light,
    darkTheme: IoliteTheme.dark,
    builder: (context, child) => Stack(
      children: [
        child ?? const SizedBox.shrink(),
        PendingRequests(services: services),
      ],
    ),
    home: _Root(services: services),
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
        listenable: session,
        builder: (context, _) => switch (session.status) {
          SessionStatus.loading => const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          ),
          SessionStatus.unknown => _Message(
            services: services,
            title: "Your data keys can't be read right now",
            body: session.problem ?? '',
            onRetry: session.refresh,
          ),
          SessionStatus.needsDataKey => SetupScreen(session: session),
          SessionStatus.ready => HomeScreen(session: session),
        },
      );
    },
  );
}

class _Message extends StatelessWidget {
  final Services services;
  final String title;
  final String body;
  final VoidCallback? onRetry;

  const _Message({
    required this.services,
    required this.title,
    required this.body,
    this.onRetry,
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(body),
              const SizedBox(height: 24),
              Row(
                children: [
                  if (onRetry != null) ...[
                    FilledButton(
                      onPressed: onRetry,
                      child: const Text('Try again'),
                    ),
                    const SizedBox(width: 12),
                  ],
                  TextButton(
                    onPressed: services.logout,
                    child: const Text('Log out'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
