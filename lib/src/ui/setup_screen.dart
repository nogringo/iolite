import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'centered_scroll.dart';
import 'form_widgets.dart';
import 'identity_menu.dart';
import 'l10n.dart';
import 'signer_form.dart';
import 'theme.dart';

/// First launch: the identity has no data key for messages yet.
class SetupScreen extends StatelessWidget {
  final Session session;

  const SetupScreen({super.key, required this.session});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(actions: [IdentityMenu(session: session)]),
      body: SafeArea(
        child: CenteredScroll(
          maxWidth: 480 + 2 * SignerForm.gutter,
          padding: const EdgeInsets.symmetric(
            horizontal: 24 - SignerForm.gutter,
            vertical: 24,
          ),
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
                        l10n.addDataKey,
                        style: theme.textTheme.headlineMedium,
                      ),
                    ),
                    const SizedBox(height: 20),
                    _Role(
                      axis: KeyAxis.identity,
                      title: l10n.yourIdentity,
                      body: l10n.yourIdentityRole,
                    ),
                    const SizedBox(height: 12),
                    _Role(
                      axis: KeyAxis.data,
                      title: l10n.yourDataKey,
                      body: l10n.yourDataKeyRole,
                    ),
                    const SizedBox(height: 28),
                  ],
                ),
              ),
              SignerForm(
                services: session.services,
                axis: KeyAxis.data,
                allowCreate: true,
                identityPubkey: session.pubkey,
                onSigner: (picked) =>
                    session.addDataKey(picked.signer, bunker: picked.bunker),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: SignerForm.inset,
                child: Text(
                  l10n.identityAskedOnce,
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Role extends StatelessWidget {
  final KeyAxis axis;
  final String title;
  final String body;

  const _Role({required this.axis, required this.title, required this.body});

  @override
  Widget build(BuildContext context) => KeyRole(
    axis: axis,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        Text(body),
      ],
    ),
  );
}
