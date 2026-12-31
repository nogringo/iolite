import 'dart:math';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../cashu_tokens.dart';
import '../chat/cashu_checks.dart';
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

/// What the mint said of a token, in words.
String cashuStatus(BuildContext context, CashuCheck check) {
  final l10n = context.l10n;
  return switch (check.status) {
    .checking => l10n.checkingCashuToken,
    // someone may claim it a moment later
    .unclaimed => l10n.cashuTokenUnclaimedAt(
      TimeOfDay.fromDateTime(check.at!).format(context),
    ),
    .partlyClaimed => l10n.cashuTokenPartlyClaimed,
    .pending => l10n.cashuTokenPending,
    .claimed => l10n.cashuTokenClaimed,
    .unanswered => l10n.cashuMintUnanswered,
  };
}

/// A Cashu token in the bubble of its message.
class CashuCard extends StatelessWidget {
  final CashuToken token;
  final Color foreground;

  /// What its mint said, null when it was not asked.
  final CashuCheck? check;

  /// Asks its mint. Null where it cannot be asked.
  final VoidCallback? onCheck;

  const CashuCard({
    super.key,
    required this.token,
    required this.foreground,
    required this.check,
    required this.onCheck,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final CashuToken(:mint, :memo, :encoded) = token;
    final status = check?.status;
    return PaymentCard(
      amount: cashuAmount(l10n, token),
      details: [
        // without what comes before an @, which can pass for another mint
        'Cashu, ${mint.host}'
            '${mint.hasPort ? ':${mint.port}' : ''}'
            '${mint.path == '/' ? '' : mint.path}',
        if (check case final check?) cashuStatus(context, check),
      ],
      memo: memo,
      foreground: foreground,
      isSpent: status == .claimed,
      actions: [
        CopyPaymentButton(
          text: encoded,
          label: l10n.copyCashuToken,
          foreground: foreground,
        ),
        if (onCheck != null && status != .claimed)
          PaymentButton(
            icon: Icons.refresh,
            label: status == .unanswered ? l10n.tryAgain : l10n.checkCashuToken,
            foreground: foreground,
            onPressed: status == .checking ? null : onCheck,
          ),
      ],
    );
  }
}
