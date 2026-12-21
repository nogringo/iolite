import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'backup_dialog.dart';
import 'delete_account_dialog.dart';
import 'l10n.dart';
import 'language_dialog.dart';
import 'login_screen.dart';
import 'profile_widgets.dart';

/// The avatar of the logged identity. It opens the identities this device
/// keeps, the way to add one, the [actions] of the screen, log out and delete
/// the account. A screen without [actions] has no way to the settings either:
/// the language takes their place.
class IdentityMenu extends StatelessWidget {
  final Session session;
  final List<PopupMenuEntry<VoidCallback>> actions;

  const IdentityMenu({
    super.key,
    required this.session,
    this.actions = const [],
  });

  Future<void> _logOut(BuildContext context) async {
    if (await confirmLogOut(context, session)) await session.services.logout();
  }

  @override
  Widget build(BuildContext context) {
    final services = session.services;
    return PopupMenuButton<VoidCallback>(
      tooltip: context.l10n.account,
      borderRadius: BorderRadius.circular(kMinInteractiveDimension / 2),
      position: PopupMenuPosition.under,
      onSelected: (action) => action(),
      itemBuilder: (_) => [
        for (final pubkey in services.identities)
          PopupMenuItem(
            value: () => services.switchTo(pubkey),
            child: Row(
              children: [
                Avatar(profiles: services.profiles, pubkey: pubkey, radius: 12),
                const SizedBox(width: 12),
                Expanded(
                  child: ProfileName(
                    profiles: services.profiles,
                    pubkey: pubkey,
                  ),
                ),
                if (pubkey == session.pubkey) ...[
                  const SizedBox(width: 12),
                  const Icon(Icons.check, size: 18),
                ],
              ],
            ),
          ),
        PopupMenuItem(
          value: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => LoginScreen(services: services),
            ),
          ),
          child: Text(context.l10n.addAccount),
        ),
        const PopupMenuDivider(),
        if (actions.isEmpty)
          PopupMenuItem(
            value: () => showLanguageDialog(context, services.language),
            child: Text(context.l10n.language),
          )
        else
          ...actions,
        const PopupMenuDivider(),
        PopupMenuItem(
          value: () => _logOut(context),
          child: Text(context.l10n.logOut),
        ),
        PopupMenuItem(
          value: () => showDeleteAccountDialog(context, session),
          child: Text(
            context.l10n.deleteAccount,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      ],
      child: SizedBox.square(
        dimension: kMinInteractiveDimension,
        child: Center(
          child: Avatar(
            profiles: services.profiles,
            pubkey: session.pubkey,
            radius: 16,
          ),
        ),
      ),
    );
  }
}
