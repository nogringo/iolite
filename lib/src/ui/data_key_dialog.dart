import 'package:material_ui/material_ui.dart';

import '../data_keys/data_key_list.dart';
import '../profiles.dart';
import '../services.dart';
import 'backup_dialog.dart';
import 'l10n.dart';
import 'signer_form.dart';
import 'theme.dart';

/// Asks for a data key, [expected] when the list of [session] names it
/// already. [pastes] opens the field that takes a backup at once.
Future<void> showDataKeyDialog(
  BuildContext context,
  Session session, {
  required String title,
  required String body,
  required Future<void> Function(PickedSigner picked) onKey,
  DataKey? expected,
  bool pastes = false,
}) => showDialog<void>(
  context: context,
  builder: (dialogContext) => AlertDialog(
    title: Text(title),
    contentPadding: const EdgeInsets.fromLTRB(
      24 - SignerForm.gutter,
      16,
      24 - SignerForm.gutter,
      24,
    ),
    content: SizedBox(
      width: 440 + 2 * SignerForm.gutter,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(padding: SignerForm.inset, child: Text(body)),
            const SizedBox(height: 12),
            SignerForm(
              services: session.services,
              axis: KeyAxis.data,
              allowCreate: expected == null,
              identityPubkey: session.pubkey,
              expectedPubkey: expected?.pubkey,
              bunkerUrl: session.list.bunkers[expected?.pubkey]?.url,
              pastes: pastes,
              onSigner: (key) async {
                await onKey(key);
                if (dialogContext.mounted) Navigator.of(dialogContext).pop();
              },
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(dialogContext).pop(),
        child: Text(dialogContext.l10n.cancel),
      ),
    ],
  ),
);

/// Has the user bring [key] to this device, which cannot write without it.
Future<void> showWriteFromHereDialog(
  BuildContext context,
  Session session,
  DataKey key,
) {
  final l10n = context.l10n;
  // iolite made both keys on another device, and the backup has them
  final pastes =
      holdsIdentityKey(session) && session.list.bunkers[key.pubkey] == null;
  return showDataKeyDialog(
    context,
    session,
    title: l10n.writeFromHereTitle,
    body: pastes
        ? l10n.writeFromHereBody
        : l10n.addKeyToDeviceBody(shortNpub(key.pubkey)),
    expected: key,
    pastes: pastes,
    onKey: (found) => session.reachDataKey(found.signer),
  );
}
