import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'login_screen.dart';
import 'profile_widgets.dart';

/// The avatar of the logged identity. It opens the identities this device
/// keeps, the way to add one, the [actions] of the screen, and log out.
class IdentityMenu extends StatelessWidget {
  final Session session;
  final List<PopupMenuEntry<VoidCallback>> actions;

  const IdentityMenu({
    super.key,
    required this.session,
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) {
    final services = session.services;
    return PopupMenuButton<VoidCallback>(
      tooltip: 'Account',
      borderRadius: BorderRadius.circular(kMinInteractiveDimension / 2),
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
          child: const Text('Add an account'),
        ),
        const PopupMenuDivider(),
        ...actions,
        PopupMenuItem(value: services.logout, child: const Text('Log out')),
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
