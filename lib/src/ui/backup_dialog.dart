import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../browser_page.dart';
import '../data_keys/data_key_list.dart';
import '../services.dart';
import '../signers/signer_codec.dart';
import 'add_to_home_screen.dart';
import 'l10n.dart';
import 'secret_box.dart';

/// Null for a signer that keeps its key elsewhere.
String? nsecOf(NostrSigner? signer) =>
    switch (SignerCodec.privateKeyOf(signer)) {
      final String privateKey => Nsec(privateKey).encode(),
      null => null,
    };

/// Whether iolite holds the key of the identity of [session], and not only
/// its data keys.
bool holdsIdentityKey(Session session) => nsecOf(session.account) != null;

/// The keys of [session] in one text, which `privateKeysIn` reads: the
/// identity's first when iolite holds it, then those of the data keys this
/// device holds.
String _backupOf(Session session, AppLocalizations l10n) => [
  if (nsecOf(session.account) case final nsec?) l10n.backupIdentityLine(nsec),
  for (final key in session.list.keysOf(kDmScope))
    if (nsecOf(session.dataSigners?.signerOf(key.pubkey)) case final nsec?)
      l10n.backupDataKeyLine(nsec),
].join('\n');

/// Whether iolite holds a key of [session] that a backup would keep.
bool canBackUp(Session session) =>
    holdsIdentityKey(session) ||
    session.list
        .keysOf(kDmScope)
        .any(
          (key) => nsecOf(session.dataSigners?.signerOf(key.pubkey)) != null,
        );

/// What the backup of [session] is called, which depends on the keys iolite
/// holds.
String backUpLabel(Session session, AppLocalizations l10n) =>
    holdsIdentityKey(session) ? l10n.backUpAccount : l10n.backUpDataKey;

/// Whether the browser may erase the only keys of the account.
bool mayBeErased(Session session) =>
    session.identityBackupDue && BrowserPage.current.isErasedUnvisited;

/// Gives the user one text to keep, with every key of their account that
/// iolite holds.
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
    final whole = holdsIdentityKey(widget.session);
    return AlertDialog(
      title: Text(backUpLabel(widget.session, l10n)),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(switch (whole) {
                false => l10n.dataKeyBackupBody,
                true
                    when widget.session.backupDue &&
                        !widget.session.identityBackupDue =>
                  l10n.backupWhyOwnKey,
                true when BrowserPage.current.isErasedUnvisited =>
                  l10n.backupWhyErasable,
                true when kIsWeb => l10n.backupWhyInBrowser,
                true => l10n.backupWhy,
              }),
              const SizedBox(height: 12),
              Text(whole ? l10n.backupHow : l10n.dataKeyBackupHow),
              const SizedBox(height: 20),
              CopyButton(
                text: widget.text,
                label: l10n.copyBackup,
                copied: _copied,
                onCopied: () => setState(() => _copied = true),
                prominent: true,
              ),
              if (_copied && whole && BrowserPage.current.belongsOnHomeScreen)
                const AddToHomeScreenButton(bringsAccount: true),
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
/// Its data keys stay on this device for its next login.
Future<bool> confirmLogOut(BuildContext context, Session session) async {
  if (!session.identityBackupDue) return true;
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
