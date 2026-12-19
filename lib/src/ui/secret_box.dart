import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'l10n.dart';

/// A key or an address shown for the user to copy.
class SecretBox extends StatelessWidget {
  final String text;
  final int? maxLines;

  const SecretBox({super.key, required this.text, this.maxLines});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(12),
    ),
    child: SelectableText(
      text,
      maxLines: maxLines,
      style: const TextStyle(fontFamily: 'Roboto Mono'),
    ),
  );
}

/// Copies [text], and says so on the button itself.
class CopyButton extends StatelessWidget {
  final String text;
  final String label;
  final bool copied;
  final VoidCallback onCopied;

  const CopyButton({
    super.key,
    required this.text,
    required this.label,
    required this.copied,
    required this.onCopied,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: copied,
    child: OutlinedButton.icon(
      icon: Icon(copied ? Icons.check : Icons.copy, size: 18),
      label: Text(copied ? context.l10n.copied : label),
      onPressed: () async {
        await Clipboard.setData(ClipboardData(text: text));
        onCopied();
      },
    ),
  );
}
