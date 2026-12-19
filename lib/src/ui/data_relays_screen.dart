import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'centered_scroll.dart';
import 'identity_menu.dart';
import 'l10n.dart';
import 'relays_dialog.dart';
import 'theme.dart';

/// The identity has no private relays (NIP-37) yet: the user picks where
/// their data goes.
class DataRelaysScreen extends StatelessWidget {
  final Session session;

  const DataRelaysScreen({super.key, required this.session});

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
              Row(
                children: [
                  const KeyMark(KeyAxis.data),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        l10n.chooseDataRelays,
                        style: theme.textTheme.headlineMedium,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(l10n.chooseDataRelaysBody),
              const SizedBox(height: 12),
              Text(l10n.chooseDataRelaysAdvice),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: () => showRelaysDialog(
                  context,
                  title: l10n.dataRelays,
                  helper: l10n.chooseDataRelaysAdvice,
                  initial: const [],
                  answers: (relay) async =>
                      (await session.services.relayManager.connectRelay(relay))
                          .connected,
                  onSave: session.setDataRelays,
                ),
                child: Text(l10n.chooseRelays),
              ),
              const SizedBox(height: 16),
              Text(
                l10n.identityPublishesDataRelays,
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
