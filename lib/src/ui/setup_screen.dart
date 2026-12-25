import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'backup_dialog.dart';
import 'centered_scroll.dart';
import 'form_widgets.dart';
import 'identity_menu.dart';
import 'l10n.dart';
import 'pending_requests.dart';
import 'profile_widgets.dart';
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
        child: BelowRequests(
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
                      const SizedBox(height: 8),
                      Text(l10n.whyDataKey, style: theme.textTheme.bodyLarge),
                      const SizedBox(height: 20),
                      _Role(
                        axis: KeyAxis.identity,
                        title: l10n.yourIdentity,
                        body: l10n.yourIdentityRole,
                        account: _Account(session),
                      ),
                      const SizedBox(height: 12),
                      _Role(
                        axis: KeyAxis.data,
                        title: l10n.yourDataKey,
                        body: l10n.yourDataKeyRole,
                      ),
                      const SizedBox(height: 20),
                      if (!holdsIdentityKey(session)) ...[
                        Text(l10n.signerAsksToApproveKey),
                        const SizedBox(height: 20),
                      ],
                    ],
                  ),
                ),
                SignerForm(
                  services: session.services,
                  axis: KeyAxis.data,
                  allowCreate: true,
                  backUpLater: true,
                  identityPubkey: session.pubkey,
                  onSigner: (picked) => session.setUpDataKey(
                    picked.signer,
                    bunker: picked.bunker,
                    backupDue: picked.backupDue,
                  ),
                ),
              ],
            ),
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
  final Widget? account;

  const _Role({
    required this.axis,
    required this.title,
    required this.body,
    this.account,
  });

  @override
  Widget build(BuildContext context) => KeyRole(
    axis: axis,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            ?account,
          ],
        ),
        Text(body),
      ],
    ),
  );
}

/// Which identity is logged in, for a user who has several.
class _Account extends StatelessWidget {
  final Session session;

  const _Account(this.session);

  @override
  Widget build(BuildContext context) {
    final profiles = session.services.profiles;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Avatar(profiles: profiles, pubkey: session.pubkey, radius: 10),
        const SizedBox(width: 6),
        Flexible(
          child: ProfileName(profiles: profiles, pubkey: session.pubkey),
        ),
      ],
    );
  }
}
