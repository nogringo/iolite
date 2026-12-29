import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:material_ui/material_ui.dart';

import '../links.dart';
import 'copy_button.dart';
import 'l10n.dart';
import 'qr_code.dart';
import 'secret_box.dart';

/// Shows the address of [pubkey], the user's, to hand to whoever wants to write
/// to them: a web page, which asks for no app.
Future<void> showAddressDialog(BuildContext context, String pubkey) {
  final l10n = context.l10n;
  final address = invitationOf(pubkey);
  return showDialog<void>(
    context: context,
    builder: (_) => _AddressDialog(
      title: l10n.yourAddress,
      address: address,
      code: address,
      copyLabel: l10n.copyYourAddress,
    ),
  );
}

/// The same for who uses another Nostr app.
Future<void> showNpubDialog(BuildContext context, String pubkey) {
  final l10n = context.l10n;
  final npub = Npub(pubkey).encode();
  return showDialog<void>(
    context: context,
    builder: (_) => _AddressDialog(
      title: l10n.yourNpub,
      address: npub,
      // NIP-21, so that a phone camera opens a Nostr app
      code: 'nostr:$npub',
      copyLabel: l10n.copyNpub,
    ),
  );
}

class _AddressDialog extends StatelessWidget {
  final String title;
  final String address;

  /// What the QR code holds.
  final String code;
  final String copyLabel;

  const _AddressDialog({
    required this.title,
    required this.address,
    required this.code,
    required this.copyLabel,
  });

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(title),
    content: SizedBox(
      width: 320,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(context.l10n.npubDialogBody),
            const SizedBox(height: 16),
            Center(child: QrCodeView(data: code)),
            const SizedBox(height: 16),
            SecretBox(text: address),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.close),
      ),
      CopyButton(text: address, label: copyLabel),
    ],
  );
}
