import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'centered_scroll.dart';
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
          maxWidth: 480,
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
              SignerForm(
                services: session.services,
                axis: KeyAxis.data,
                allowCreate: true,
                identityPubkey: session.pubkey,
                onSigner: (picked) =>
                    session.addDataKey(picked.signer, bunker: picked.bunker),
              ),
              const SizedBox(height: 16),
              Text(l10n.identityAskedOnce, style: theme.textTheme.bodySmall),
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
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 6, right: 14, left: 2),
        child: KeyMark(axis),
      ),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            Text(body),
          ],
        ),
      ),
    ],
  );
}
