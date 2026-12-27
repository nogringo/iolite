import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:material_ui/material_ui.dart';

import '../links.dart';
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

class _AddressDialog extends StatefulWidget {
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
  State<_AddressDialog> createState() => _AddressDialogState();
}

class _AddressDialogState extends State<_AddressDialog> {
  var _copied = false;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 320,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(context.l10n.npubDialogBody),
            const SizedBox(height: 16),
            Center(child: QrCodeView(data: widget.code)),
            const SizedBox(height: 16),
            SecretBox(text: widget.address),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.close),
      ),
      CopyButton(
        text: widget.address,
        label: widget.copyLabel,
        copied: _copied,
        onCopied: () => setState(() => _copied = true),
      ),
    ],
  );
}
