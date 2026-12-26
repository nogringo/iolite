import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'backup_dialog.dart';
import 'delete_account_dialog.dart';
import 'edit_profile_screen.dart';
import 'l10n.dart';
import 'language_dialog.dart';
import 'login_screen.dart';
import 'menu_item.dart';
import 'npub_dialog.dart';
import 'profile_widgets.dart';
import 'theme.dart';

/// The avatar of the logged identity, with a dot while its keys are not backed
/// up. It opens the identities this device keeps, the way to add one, the
/// address, the backup while it is due, the settings and log out.
///
/// Until the account is set up there is no [onSettings]: the language and the
/// deletion of the account, which the settings hold, take their place.
class IdentityMenu extends StatelessWidget {
  final Session session;
  final VoidCallback? onSettings;

  const IdentityMenu({super.key, required this.session, this.onSettings});

  Future<void> _logOut(BuildContext context) async {
    if (await confirmLogOut(context, session)) await session.services.logout();
  }

  void _openProfile(BuildContext context) {
    if (session.profile case final editor?) openProfile(context, editor);
  }

  @override
  Widget build(BuildContext context) {
    final services = session.services;
    final l10n = context.l10n;
    final onSettings = this.onSettings;
    final backupDue = onSettings != null && session.backupDue;
    final backUp = backupDue && !holdsIdentityKey(session)
        ? l10n.backUpDataKey
        : l10n.backUpAccount;
    final dot = backupDue
        ? _Dot(holdsIdentityKey(session) ? KeyAxis.identity : KeyAxis.data)
        : null;
    return PopupMenuButton<VoidCallback>(
      tooltip: l10n.account,
      borderRadius: BorderRadius.circular(kMinInteractiveDimension / 2),
      position: PopupMenuPosition.under,
      onSelected: (action) => action(),
      itemBuilder: (_) => [
        for (final pubkey in services.identities)
          MenuItem(
            value: pubkey == session.pubkey
                ? () => _openProfile(context)
                : () => services.switchTo(pubkey),
            child: Semantics(
              selected: pubkey == session.pubkey,
              child: Row(
                children: [
                  Avatar(
                    profiles: services.profiles,
                    pubkey: pubkey,
                    radius: 12,
                  ),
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
          ),
        MenuItem(
          value: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => LoginScreen(services: services),
            ),
          ),
          child: Text(l10n.addAccount),
        ),
        const PopupMenuDivider(),
        if (onSettings == null)
          MenuItem(
            value: () => showLanguageDialog(context, services.language),
            child: Text(l10n.language),
          )
        else ...[
          MenuItem(
            value: () => showNpubDialog(context, session.pubkey),
            child: Text(l10n.yourAddress),
          ),
          if (dot != null)
            MenuItem(
              value: () => showBackupDialog(context, session),
              child: Row(
                children: [
                  Expanded(child: Text(backUp)),
                  const SizedBox(width: 12),
                  dot,
                ],
              ),
            ),
          MenuItem(value: onSettings, child: Text(l10n.settings)),
        ],
        const PopupMenuDivider(),
        MenuItem(value: () => _logOut(context), child: Text(l10n.logOut)),
        if (onSettings == null)
          MenuItem(
            value: () => showDeleteAccountDialog(context, session),
            destroys: true,
            child: Text(l10n.deleteAccount),
          ),
      ],
      child: SizedBox.square(
        dimension: kMinInteractiveDimension,
        child: Center(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Avatar(
                profiles: services.profiles,
                pubkey: session.pubkey,
                radius: 16,
              ),
              if (dot != null)
                Positioned(
                  top: -2,
                  right: -2,
                  child: Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surface,
                      shape: BoxShape.circle,
                    ),
                    child: Semantics(label: backUp, child: dot),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Says that the keys of [axis] wait for their backup.
class _Dot extends StatelessWidget {
  final KeyAxis axis;

  const _Dot(this.axis);

  @override
  Widget build(BuildContext context) => Container(
    width: 10,
    height: 10,
    decoration: BoxDecoration(
      color: axis.color(Theme.of(context).colorScheme),
      shape: BoxShape.circle,
    ),
  );
}
