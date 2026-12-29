import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'l10n.dart';

/// Copies [text] for the button that [builder] makes, which says so for a
/// moment.
class Copier extends StatefulWidget {
  static const saysSoFor = Duration(seconds: 3);

  final String text;
  final VoidCallback? onCopied;
  final Widget Function(BuildContext context, bool copied, VoidCallback copy)
  builder;

  const Copier({
    super.key,
    required this.text,
    this.onCopied,
    required this.builder,
  });

  @override
  State<Copier> createState() => _CopierState();
}

class _CopierState extends State<Copier> {
  var _copied = false;
  Timer? _reset;

  @override
  void didUpdateWidget(Copier oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text == oldWidget.text) return;
    _reset?.cancel();
    _copied = false;
  }

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    final text = widget.text;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted || text != widget.text) return;
    setState(() => _copied = true);
    _reset?.cancel();
    _reset = Timer(Copier.saysSoFor, () => setState(() => _copied = false));
    widget.onCopied?.call();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _copied, _copy);
}

/// Copies [text], and says so on the button itself.
class CopyButton extends StatelessWidget {
  final String text;
  final String label;
  final VoidCallback? onCopied;

  /// Whether to stand out, where copying comes first.
  final bool prominent;

  /// Whether the next step stands out instead of a [prominent] button.
  final bool done;

  const CopyButton({
    super.key,
    required this.text,
    required this.label,
    this.onCopied,
    this.prominent = false,
    this.done = false,
  });

  @override
  Widget build(BuildContext context) => Copier(
    text: text,
    onCopied: onCopied,
    builder: (context, copied, copy) {
      final icon = Icon(copied ? Icons.check : Icons.copy, size: 18);
      final child = Text(copied ? context.l10n.copied : label);
      return Semantics(
        liveRegion: copied,
        child: switch ((prominent, copied || done)) {
          (false, _) => OutlinedButton.icon(
            icon: icon,
            label: child,
            onPressed: copy,
          ),
          (true, false) => FilledButton.icon(
            icon: icon,
            label: child,
            onPressed: copy,
          ),
          // not outlined: another type of button would lose the keyboard focus
          (true, true) => FilledButton.tonalIcon(
            icon: icon,
            label: child,
            onPressed: copy,
          ),
        },
      );
    },
  );
}

/// The same with less weight, beside what it copies.
class CopyTextButton extends StatelessWidget {
  final String text;
  final String label;

  const CopyTextButton({super.key, required this.text, required this.label});

  @override
  Widget build(BuildContext context) => Copier(
    text: text,
    builder: (context, copied, copy) => Semantics(
      liveRegion: copied,
      child: TextButton.icon(
        icon: Icon(copied ? Icons.check : Icons.copy, size: 16),
        label: Text(copied ? context.l10n.copied : label),
        onPressed: copy,
      ),
    ),
  );
}

/// The same with an icon alone.
class CopyIconButton extends StatelessWidget {
  final String text;
  final String tooltip;
  final double size;

  const CopyIconButton({
    super.key,
    required this.text,
    required this.tooltip,
    this.size = 20,
  });

  @override
  Widget build(BuildContext context) => Copier(
    text: text,
    builder: (context, copied, copy) => Semantics(
      liveRegion: copied,
      child: IconButton(
        tooltip: copied ? context.l10n.copied : tooltip,
        icon: Icon(copied ? Icons.check : Icons.copy, size: size),
        onPressed: copy,
      ),
    ),
  );
}
