import 'package:material_ui/material_ui.dart';

import '../config.dart';
import '../services.dart';
import 'centered_scroll.dart';
import 'create_identity_screen.dart';
import 'l10n.dart';
import 'language_dialog.dart';
import 'signer_form.dart';
import 'theme.dart';

class LoginScreen extends StatelessWidget {
  final Services services;

  const LoginScreen({super.key, required this.services});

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
            onPressed: () => showLanguageDialog(context, services.language),
          ),
        ],
      ),
      body: SafeArea(
        child: CenteredScroll(
          maxWidth: 440,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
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
              const SizedBox(height: 12),
              _KeyRole(axis: KeyAxis.identity, text: l10n.loginIdentityRole),
              const SizedBox(height: 4),
              _KeyRole(axis: KeyAxis.data, text: l10n.loginDataRole),
              const SizedBox(height: 28),
              Semantics(
                header: true,
                child: Text(l10n.logIn, style: theme.textTheme.titleLarge),
              ),
              const SizedBox(height: 4),
              SignerForm(
                services: services,
                axis: KeyAxis.identity,
                onSigner: (picked) async {
                  await services.login(picked.signer);
                  if (context.mounted) {
                    Navigator.of(context).popUntil((route) => route.isFirst);
                  }
                },
              ),
              const Divider(height: 32),
              Row(
                children: [
                  Expanded(child: Text(l10n.newToNostr)),
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            CreateIdentityScreen(services: services),
                      ),
                    ),
                    child: Text(l10n.createIdentity),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _KeyRole extends StatelessWidget {
  final KeyAxis axis;
  final String text;

  const _KeyRole({required this.axis, required this.text});

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 6, right: 14, left: 2),
        child: KeyMark(axis),
      ),
      Expanded(child: Text(text, style: Theme.of(context).textTheme.bodyLarge)),
    ],
  );
}
