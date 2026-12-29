import 'package:material_ui/material_ui.dart';

import 'copy_button.dart';
import 'l10n.dart';

/// Gives the user the [nsec] of their identity, to put in a signer.
Future<void> showMoveToSignerDialog(BuildContext context, String nsec) =>
    showDialog<void>(
      context: context,
      builder: (_) => _MoveToSignerDialog(nsec: nsec),
    );

class _MoveToSignerDialog extends StatelessWidget {
  final String nsec;

  const _MoveToSignerDialog({required this.nsec});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.moveToSigner),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.nsecSaferElsewhere),
              const SizedBox(height: 12),
              Text(l10n.whoeverHasNsec),
              const SizedBox(height: 20),
              CopyButton(text: nsec, label: l10n.copyNsec, prominent: true),
            ],
          ),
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
