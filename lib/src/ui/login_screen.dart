import 'package:material_ui/material_ui.dart';

import '../config.dart';
import '../services.dart';
import 'centered_scroll.dart';
import 'create_identity_screen.dart';
import 'form_widgets.dart';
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
          maxWidth: 440 + 2 * SignerForm.gutter,
          padding: const EdgeInsets.symmetric(
            horizontal: 24 - SignerForm.gutter,
            vertical: 24,
          ),
          alignment: const Alignment(0, -0.2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: SignerForm.inset,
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
                          child: Text(
                            appName,
                            style: theme.textTheme.headlineMedium,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text(l10n.loginIntro, style: theme.textTheme.bodyLarge),
                    const SizedBox(height: 12),
                    KeyRole(
                      axis: KeyAxis.identity,
                      child: Text(
                        l10n.loginIdentityRole,
                        style: theme.textTheme.bodyLarge,
                      ),
                    ),
                    const SizedBox(height: 4),
                    KeyRole(
                      axis: KeyAxis.data,
                      child: Text(
                        l10n.loginDataRole,
                        style: theme.textTheme.bodyLarge,
                      ),
                    ),
                    const SizedBox(height: 28),
                    Semantics(
                      header: true,
                      child: Text(
                        l10n.logIn,
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(l10n.whatASignerIs),
                    const SizedBox(height: 12),
                  ],
                ),
              ),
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
              Padding(
                padding: SignerForm.inset,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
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
            ],
          ),
        ),
      ),
    );
  }
}
