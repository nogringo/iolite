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

  /// Whether to stand out until [copied], where copying comes first.
  final bool prominent;

  const CopyButton({
    super.key,
    required this.text,
    required this.label,
    required this.copied,
    required this.onCopied,
    this.prominent = false,
  });

  @override
  Widget build(BuildContext context) {
    final icon = Icon(copied ? Icons.check : Icons.copy, size: 18);
    final child = Text(copied ? context.l10n.copied : label);
    return Semantics(
      liveRegion: copied,
      child: switch ((prominent, copied)) {
        (false, _) => OutlinedButton.icon(
          icon: icon,
          label: child,
          onPressed: _copy,
        ),
        (true, false) => FilledButton.icon(
          icon: icon,
          label: child,
          onPressed: _copy,
        ),
        // not outlined: another type of button would lose the keyboard focus
        (true, true) => FilledButton.tonalIcon(
          icon: icon,
          label: child,
          onPressed: _copy,
        ),
      },
    );
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: text));
    onCopied();
  }
}
