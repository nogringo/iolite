import 'package:material_ui/material_ui.dart';

import 'l10n.dart';

/// Offers the home screen to someone who has no account in this browser yet.
class HomeScreenOffer extends StatelessWidget {
  const HomeScreenOffer({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
        child: Column(
          children: [
            Text(context.l10n.homeScreenOffer, textAlign: TextAlign.center),
            const AddToHomeScreenButton(),
          ],
        ),
      ),
    );
  }
}

class AddToHomeScreenButton extends StatelessWidget {
  /// Whether the user has an account in this browser to take along.
  final bool bringsAccount;

  const AddToHomeScreenButton({super.key, this.bringsAccount = false});

  @override
  Widget build(BuildContext context) => TextButton.icon(
    icon: const Icon(Icons.add_box_outlined, size: 18),
    label: Text(context.l10n.addToHomeScreen),
    onPressed: () => showDialog<void>(
      context: context,
      builder: (_) => _Steps(bringsAccount: bringsAccount),
    ),
  );
}

/// How to do it by hand: Safari has nothing for a page to do it.
class _Steps extends StatelessWidget {
  final bool bringsAccount;

  const _Steps({required this.bringsAccount});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final steps = [
      l10n.homeScreenShare,
      l10n.homeScreenAdd,
      bringsAccount ? l10n.homeScreenRestore : l10n.homeScreenStart,
    ];
    return AlertDialog(
      scrollable: true,
      title: Text(l10n.addToHomeScreen),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            for (final (index, step) in steps.indexed)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 12,
                children: [
                  Text('${index + 1}.'),
                  Expanded(child: Text(step)),
                ],
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.close),
        ),
      ],
    );
  }
}
