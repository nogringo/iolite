import 'package:material_ui/material_ui.dart';

import '../push/push_subscriptions.dart';
import '../services.dart';
import 'centered_scroll.dart';
import 'delete_account_dialog.dart';
import 'edit_profile_screen.dart';
import 'keys_screen.dart';
import 'l10n.dart';
import 'language_dialog.dart';
import 'moderation.dart';
import 'notifications_dialog.dart';

/// What the user sets for the identity of [session], and for this device.
class SettingsScreen extends StatelessWidget {
  static const _maxWidth = 620.0;
  static const _gutter = 20.0;

  final Session session;

  /// Null where iolite cannot be woken for new messages.
  final PushSubscriptions? push;

  const SettingsScreen({super.key, required this.session, this.push});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final services = session.services;
    final chat = session.chat!;

    void open(Widget screen) =>
        Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => screen));

    Widget entry(
      IconData icon,
      String title,
      VoidCallback onTap, {
      Color? color,
    }) => ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: _gutter),
      iconColor: color,
      textColor: color,
      leading: Icon(icon),
      title: Text(title),
      onTap: onTap,
    );

    return Scaffold(
      appBar: ColumnAppBar(
        title: Text(l10n.settings),
        maxWidth: _maxWidth,
        gutter: _gutter,
      ),
      body: CenteredScroll(
        maxWidth: _maxWidth + 2 * _gutter,
        padding: const EdgeInsets.only(top: 8, bottom: 40),
        alignment: Alignment.topCenter,
        child: Column(
          children: [
            entry(
              Icons.person_outline,
              l10n.editProfile,
              () => openProfile(context, session.profile!),
            ),
            entry(
              Icons.key_outlined,
              l10n.keysAndServers,
              () => open(KeysScreen(session: session)),
            ),
            if (push case final push?)
              entry(
                Icons.notifications_outlined,
                l10n.notifications,
                () => showNotificationsDialog(context, chat, push),
              ),
            entry(
              Icons.block,
              l10n.blockedAccounts,
              () =>
                  open(BlockedScreen(chat: chat, profiles: services.profiles)),
            ),
            entry(
              Icons.language,
              l10n.language,
              () => showLanguageDialog(context, services.language),
            ),
            const Divider(height: 17, indent: _gutter, endIndent: _gutter),
            entry(
              Icons.delete_outline,
              l10n.deleteAccount,
              () => showDeleteAccountDialog(context, session),
              color: Theme.of(context).colorScheme.error,
            ),
          ],
        ),
      ),
    );
  }
}
