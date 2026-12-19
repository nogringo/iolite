import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'l10n.dart';

/// A key or an address shown for the user to copy.
class SecretBox extends StatefulWidget {
  final String text;
  final int? maxLines;

  /// Whether to mask [text] until the user asks to see it.
  final bool masked;

  const SecretBox({
    super.key,
    required this.text,
    this.maxLines,
    this.masked = false,
  });

  @override
  State<SecretBox> createState() => _SecretBoxState();
}

class _SecretBoxState extends State<SecretBox> {
  static const _style = TextStyle(fontFamily: 'Roboto Mono');

  late var _hidden = widget.masked;

  /// Keeps the bech32 prefix, which tells what is masked.
  String get _mask {
    final start = widget.text.indexOf('1') + 1;
    return widget.text.substring(0, start) +
        '\u2022' * (widget.text.length - start);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Expanded(
            // not selectable while masked: the dots would be saved as the key
            child: _hidden
                ? Text(_mask, semanticsLabel: l10n.keyHidden, style: _style)
                : SelectableText(
                    widget.text,
                    maxLines: widget.maxLines,
                    style: _style,
                  ),
          ),
          if (widget.masked) ...[
            const SizedBox(width: 4),
            IconButton(
              tooltip: _hidden ? l10n.showKey : l10n.hideKey,
              icon: Icon(
                _hidden
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
              onPressed: () => setState(() => _hidden = !_hidden),
            ),
          ],
        ],
      ),
    );
  }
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
