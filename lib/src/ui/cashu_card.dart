import 'dart:math';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../cashu_tokens.dart';
import 'l10n.dart';
import 'payment_card.dart';

/// The units NUT-01 counts in the smallest part of a currency. The others show
/// as the mint counts them.
final _currency = RegExp(r'^(?:[a-z]{3}|usd[ct]|eurc)$');

/// How much [token] is worth, with its unit.
String cashuAmount(AppLocalizations l10n, CashuToken token) {
  final CashuToken(:amount, :unit) = token;
  if (unit == 'sat' || unit == 'btc') return l10n.satoshis(amount);
  if (!_currency.hasMatch(unit)) {
    return '${NumberFormat.decimalPattern(l10n.localeName).format(amount)} '
        '$unit';
  }
  final code = unit.toUpperCase();
  final format = NumberFormat.currency(
    locale: l10n.localeName,
    name: code,
    customPattern: '#,##0.00',
  );
  return '${format.format(amount / pow(10, format.decimalDigits!))} $code';
}

/// A Cashu token in the bubble of its message.
class CashuCard extends StatelessWidget {
  final CashuToken token;
  final Color foreground;

  const CashuCard({super.key, required this.token, required this.foreground});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final CashuToken(:mint, :memo, :encoded) = token;
    return PaymentCard(
      amount: cashuAmount(l10n, token),
      details: [
        // without what comes before an @, which can pass for another mint
        'Cashu, ${mint.host}'
            '${mint.hasPort ? ':${mint.port}' : ''}'
            '${mint.path == '/' ? '' : mint.path}',
      ],
      memo: memo,
      foreground: foreground,
      actions: [
        CopyPaymentButton(
          text: encoded,
          label: l10n.copyCashuToken,
          foreground: foreground,
        ),
      ],
    );
  }
}
