import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'centered_scroll.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'signer_form.dart';
import 'theme.dart';

/// Logs in an identity that exists already.
class SignInScreen extends StatelessWidget {
  final Services services;

  const SignInScreen({super.key, required this.services});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(),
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
                    Semantics(
                      header: true,
                      child: Text(
                        l10n.logIn,
                        style: theme.textTheme.headlineMedium,
                      ),
                    ),
                    const SizedBox(height: 16),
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
                    const SizedBox(height: 20),
                    Text(l10n.whatASignerIs),
                    const SizedBox(height: 12),
                  ],
                ),
              ),
              SignerForm(
                services: services,
                axis: KeyAxis.identity,
                onSigner: (picked) async {
                  await services.login(
                    picked.signer,
                    dataKeys: picked.dataKeys,
                  );
                  if (context.mounted) {
                    Navigator.of(context).popUntil((route) => route.isFirst);
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
