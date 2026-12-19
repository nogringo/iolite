import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data_keys/data_key_list.dart';
import '../services.dart';
import '../signers/signer_codec.dart';
import 'l10n.dart';
import 'secret_box.dart';

/// Null for a signer that keeps its key elsewhere.
String? nsecOf(NostrSigner? signer) =>
    switch (SignerCodec.privateKeyOf(signer)) {
      final String privateKey => Nsec(privateKey).encode(),
      null => null,
    };

/// The keys of [session] in one text, which `privateKeysIn` reads: the
/// identity's first, then those of the data keys this device holds.
String _backupOf(Session session, AppLocalizations l10n) => [
  l10n.backupIdentityLine(nsecOf(session.account)!),
  for (final key in session.list.keysOf(kDmScope))
    if (nsecOf(session.dataSigners?.signerOf(key.pubkey)) case final nsec?)
      l10n.backupDataKeyLine(nsec),
].join('\n');

/// Gives the user one text to keep, with every key of their account. For an
/// identity whose key iolite holds.
Future<void> showBackupDialog(BuildContext context, Session session) =>
    showDialog<void>(
      context: context,
      builder: (context) => _BackupDialog(
        session: session,
        text: _backupOf(session, context.l10n),
      ),
    );

class _BackupDialog extends StatefulWidget {
  final Session session;
  final String text;

  const _BackupDialog({required this.session, required this.text});

  @override
  State<_BackupDialog> createState() => _BackupDialogState();
}

class _BackupDialogState extends State<_BackupDialog> {
  var _copied = false;

  Future<void> _saved() async {
    await widget.session.backupSaved();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.backUpAccount),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(kIsWeb ? l10n.backupWhyInBrowser : l10n.backupWhy),
              const SizedBox(height: 12),
              Text(l10n.backupHow),
              const SizedBox(height: 20),
              CopyButton(
                text: widget.text,
                label: l10n.copyBackup,
                copied: _copied,
                onCopied: () => setState(() => _copied = true),
                prominent: true,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.later),
        ),
        if (_copied)
          FilledButton(onPressed: _saved, child: Text(l10n.savedIt))
        else
          FilledButton.tonal(onPressed: _saved, child: Text(l10n.savedIt)),
      ],
    );
  }
}

/// Whether to log [session] out, asked when its keys would be lost with it.
Future<bool> confirmLogOut(BuildContext context, Session session) async {
  if (!session.backupDue) return true;
  final l10n = context.l10n;
  final logsOut = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(l10n.notBackedUpTitle),
      content: SizedBox(width: 400, child: Text(l10n.notBackedUpBody)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text(l10n.cancel),
        ),
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(dialogContext).colorScheme.error,
          ),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(l10n.logOutAnyway),
        ),
        FilledButton(
          onPressed: () {
            Navigator.of(dialogContext).pop();
            showBackupDialog(context, session);
          },
          child: Text(l10n.backUp),
        ),
      ],
    ),
  );
  return logsOut ?? false;
}
