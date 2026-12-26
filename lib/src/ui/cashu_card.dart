import 'dart:math';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../cashu_tokens.dart';
import 'l10n.dart';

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

/// [text] with a few words in place of each Cashu token.
String nameCashuTokens(AppLocalizations l10n, String text) {
  final named = StringBuffer();
  var at = 0;
  for (final (:start, :end, :token) in cashuTokensIn(text)) {
    named
      ..write(text.substring(at, start))
      ..write(l10n.cashuToken(cashuAmount(l10n, token)));
    at = end;
  }
  named.write(text.substring(at));
  return named.toString();
}

/// A Cashu token in the bubble of its message.
class CashuCard extends StatefulWidget {
  final CashuToken token;
  final Color foreground;

  const CashuCard({super.key, required this.token, required this.foreground});

  @override
  State<CashuCard> createState() => _CashuCardState();
}

class _CashuCardState extends State<CashuCard> {
  var _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.token.encoded));
    if (mounted) setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final CashuCard(:token, :foreground) = widget;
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
            // where the button starts its icon
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  cashuAmount(l10n, token),
                  style: TextStyle(
                    color: foreground,
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  // without what comes before an @, which can pass for another mint
                  'Cashu, ${token.mint.host}'
                  '${token.mint.hasPort ? ':${token.mint.port}' : ''}'
                  '${token.mint.path == '/' ? '' : token.mint.path}',
                  style: TextStyle(color: faded, fontSize: 12),
                ),
                if (token.memo case final memo?)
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
          TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: foreground,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            icon: Icon(_copied ? Icons.check : Icons.copy, size: 16),
            label: Text(_copied ? l10n.copied : l10n.copyCashuToken),
            onPressed: _copy,
          ),
        ],
      ),
    );
  }
}
