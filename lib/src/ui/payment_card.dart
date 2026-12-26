import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'l10n.dart';

/// Money in the bubble of its message.
class PaymentCard extends StatelessWidget {
  final String amount;

  /// What it is, one line each.
  final List<String> details;

  /// What its author wrote about it.
  final String? memo;
  final List<Widget> actions;
  final Color foreground;

  const PaymentCard({
    super.key,
    required this.amount,
    required this.details,
    required this.memo,
    required this.actions,
    required this.foreground,
  });

  @override
  Widget build(BuildContext context) {
    final faded = foreground.withValues(alpha: 0.75);
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 10, 4, 4),
      decoration: BoxDecoration(
        color: foreground.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            // where the buttons start their icon
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  amount,
                  style: TextStyle(
                    color: foreground,
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                for (final detail in details)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      detail,
                      style: TextStyle(color: faded, fontSize: 12),
                    ),
                  ),
                if (memo case final memo?)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      memo,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: foreground,
                        fontSize: 14,
                        height: 1.3,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Wrap(children: actions),
        ],
      ),
    );
  }
}

class PaymentButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color foreground;
  final VoidCallback onPressed;

  const PaymentButton({
    super.key,
    required this.icon,
    required this.label,
    required this.foreground,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) => TextButton.icon(
    style: TextButton.styleFrom(
      foregroundColor: foreground,
      padding: const EdgeInsets.symmetric(horizontal: 8),
    ),
    icon: Icon(icon, size: 16),
    label: Text(label),
    onPressed: onPressed,
  );
}

/// Copies [text], and says so in place of [label].
class CopyPaymentButton extends StatefulWidget {
  final String text;
  final String label;
  final Color foreground;

  const CopyPaymentButton({
    super.key,
    required this.text,
    required this.label,
    required this.foreground,
  });

  @override
  State<CopyPaymentButton> createState() => _CopyPaymentButtonState();
}

class _CopyPaymentButtonState extends State<CopyPaymentButton> {
  var _copied = false;

  @override
  void didUpdateWidget(CopyPaymentButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text) _copied = false;
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (mounted) setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) => PaymentButton(
    icon: _copied ? Icons.check : Icons.copy,
    label: _copied ? context.l10n.copied : widget.label,
    foreground: widget.foreground,
    onPressed: _copy,
  );
}
