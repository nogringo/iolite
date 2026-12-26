import 'package:collection/collection.dart';

import '../cashu_tokens.dart';
import '../lightning_invoices.dart';
import 'cashu_card.dart';
import 'l10n.dart';
import 'lightning_card.dart';

/// [text] in pieces: what [found] shows in its place, and [ofWords] for what
/// is around.
List<T> cutAround<T>(
  String text,
  Iterable<({int start, int end, T shown})> found,
  T Function(String words) ofWords,
) {
  final pieces = <T>[];
  var at = 0;
  for (final (:start, :end, :shown) in found.sortedBy((it) => it.start)) {
    // two in marks of code may share one
    if (start < at) continue;
    if (start > at) pieces.add(ofWords(text.substring(at, start)));
    pieces.add(shown);
    at = end;
  }
  if (at < text.length) pieces.add(ofWords(text.substring(at)));
  return pieces;
}

/// [text] with a few words in place of each Cashu token and of each Lightning
/// invoice.
String namePayments(AppLocalizations l10n, String text) => cutAround(text, [
  for (final (:start, :end, :token) in cashuTokensIn(text))
    (start: start, end: end, shown: l10n.cashuToken(cashuAmount(l10n, token))),
  for (final (:start, :end, :invoice) in lightningInvoicesIn(text))
    (
      start: start,
      end: end,
      shown: switch (invoiceAmount(l10n, invoice)) {
        final amount? => l10n.lightningInvoiceOf(amount),
        null => l10n.lightningInvoice,
      },
    ),
], (words) => words).join();
