import 'package:material_ui/material_ui.dart';

import '../config.dart';
import '../services.dart';
import 'centered_scroll.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'language_dialog.dart';
import 'sign_in_screen.dart';
import 'theme.dart';

/// One tap to an account for who has none, and the way in for who has a key.
class LoginScreen extends StatefulWidget {
  final Services services;

  const LoginScreen({super.key, required this.services});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  var _busy = false;
  String? _error;

  Services get _services => widget.services;

  Future<void> _create() async {
    final l10n = context.l10n;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _services.createIdentity();
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    } on Exception catch (e) {
      _error = l10n.notCreated('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _signIn() => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => SignInScreen(services: _services)),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        actions: [
          IconButton(
            tooltip: l10n.language,
            icon: const Icon(Icons.language),
            onPressed: () => showLanguageDialog(context, _services.language),
          ),
        ],
      ),
      body: SafeArea(
        child: CenteredScroll(
          maxWidth: 400,
          alignment: const Alignment(0, -0.2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const KeyMark(KeyAxis.identity, size: 14),
                  const SizedBox(width: 6),
                  const KeyMark(KeyAxis.data, size: 14),
                  const SizedBox(width: 14),
                  Semantics(
                    header: true,
                    child: Text(appName, style: theme.textTheme.headlineMedium),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(l10n.loginIntro, style: theme.textTheme.bodyLarge),
              const SizedBox(height: 28),
              FilledButton(
                onPressed: _busy ? null : _create,
                child: Text(
                  _services.session.value == null
                      ? l10n.getStarted
                      : l10n.createAccount,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                l10n.getStartedHint,
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 24),
              OutlinedButton(
                onPressed: _busy ? null : _signIn,
                child: Text(l10n.haveKey),
              ),
              if (_error case final error?) ...[
                const SizedBox(height: 12),
                ErrorText(error),
              ],
              if (_busy) ...[
                const SizedBox(height: 16),
                LinearProgressIndicator(semanticsLabel: l10n.working),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
