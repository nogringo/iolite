import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:material_ui/material_ui.dart';

import 'l10n.dart';
import 'qr_code.dart';
import 'secret_box.dart';

/// Shows the npub of [pubkey], the user's, to hand to whoever wants to write
/// to them.
Future<void> showNpubDialog(BuildContext context, String pubkey) =>
    showDialog<void>(
      context: context,
      builder: (_) => _NpubDialog(npub: Npub(pubkey).encode()),
    );

class _NpubDialog extends StatefulWidget {
  final String npub;

  const _NpubDialog({required this.npub});

  @override
  State<_NpubDialog> createState() => _NpubDialogState();
}

class _NpubDialogState extends State<_NpubDialog> {
  var _copied = false;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.yourNpub),
    content: SizedBox(
      width: 320,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(context.l10n.npubDialogBody),
            const SizedBox(height: 16),
            // NIP-21, so that a phone camera opens a Nostr app
            Center(child: QrCodeView(data: 'nostr:${widget.npub}')),
            const SizedBox(height: 16),
            SecretBox(text: widget.npub),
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
        text: widget.npub,
        label: context.l10n.copyNpub,
        copied: _copied,
        onCopied: () => setState(() => _copied = true),
      ),
    ],
  );
}
