import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import '../config.dart';
import 'l10n.dart';
import 'theme.dart';

/// On Linux, the keys are in the keyring of the desktop. A light one may have
/// none, and the user may leave it locked: says so until it opens.
Future<void> untilKeyringOpens() async {
  if (await _opens()) return;
  final opened = Completer<void>();
  runApp(
    MaterialApp(
      title: appName,
      debugShowCheckedModeBanner: false,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: IoliteTheme.light,
      darkTheme: IoliteTheme.dark,
      home: _KeyringScreen(onOpened: opened.complete),
    ),
  );
  await opened.future;
}

Future<bool> _opens() async {
  try {
    await const FlutterSecureStorage().containsKey(key: 'iolite_identities');
    return true;
  } on PlatformException {
    return false;
  }
}

class _KeyringScreen extends StatefulWidget {
  final VoidCallback onOpened;

  const _KeyringScreen({required this.onOpened});

  @override
  State<_KeyringScreen> createState() => _KeyringScreenState();
}

class _KeyringScreenState extends State<_KeyringScreen> {
  var _isTrying = false;

  Future<void> _try() async {
    setState(() => _isTrying = true);
    if (await _opens()) return widget.onOpened();
    if (mounted) setState(() => _isTrying = false);
  }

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
              Semantics(
                header: true,
                child: Text(
                  context.l10n.keyringClosed,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              const SizedBox(height: 8),
              Text(context.l10n.keyringClosedBody),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: _isTrying ? null : _try,
                child: Text(context.l10n.tryAgain),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
