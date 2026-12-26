import 'dart:async';

import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';

import '../lightning_invoices.dart';
import 'l10n.dart';
import 'payment_card.dart';

/// How much [invoice] asks for, null when the payer chooses.
String? invoiceAmount(AppLocalizations l10n, LightningInvoice invoice) =>
    switch (invoice.millisatoshis) {
      final amount? => l10n.satoshis(amount / 1000),
      null => null,
    };

/// A Lightning invoice in the bubble of its message.
class LightningCard extends StatefulWidget {
  final LightningInvoice invoice;
  final Color foreground;

  /// Null where the user is not the one to pay.
  final VoidCallback? onPay;

  const LightningCard({
    super.key,
    required this.invoice,
    required this.foreground,
    required this.onPay,
  });

  @override
  State<LightningCard> createState() => _LightningCardState();
}

class _LightningCardState extends State<LightningCard> {
  Timer? _expiry;

  @override
  void initState() {
    super.initState();
    _awaitExpiry();
  }

  @override
  void didUpdateWidget(LightningCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.invoice.expiresAt != oldWidget.invoice.expiresAt) _awaitExpiry();
  }

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  void _awaitExpiry() {
    _expiry?.cancel();
    if (widget.invoice.isExpired) return;
    final left = widget.invoice.expiresAt.difference(DateTime.now());
    const day = Duration(days: 1);
    // a day at a time: the web does not wait for more than 24
    _expiry = Timer(left < day ? left : day, () => setState(_awaitExpiry));
  }

  String _expiryText(BuildContext context) {
    final l10n = context.l10n;
    final at = widget.invoice.expiresAt;
    if (widget.invoice.isExpired) return l10n.invoiceExpired;
    return DateUtils.isSameDay(at, DateTime.now())
        ? l10n.invoiceExpiresAt(TimeOfDay.fromDateTime(at).format(context))
        : l10n.invoiceExpiresOn(DateFormat.yMMMd(l10n.localeName).format(at));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final LightningCard(:invoice, :foreground, :onPay) = widget;
    return PaymentCard(
      amount: invoiceAmount(l10n, invoice) ?? l10n.anyAmount,
      details: [l10n.lightningInvoice, _expiryText(context)],
      memo: invoice.description,
      foreground: foreground,
      actions: [
        if (onPay != null && !invoice.isExpired)
          PaymentButton(
            icon: Icons.bolt,
            label: l10n.payInvoice,
            foreground: foreground,
            onPressed: onPay,
          ),
        CopyPaymentButton(
          text: invoice.encoded,
          label: l10n.copyInvoice,
          foreground: foreground,
        ),
      ],
    );
  }
}
