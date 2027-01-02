import 'package:collection/collection.dart';
import 'package:mime/mime.dart';

import '../cashu_tokens.dart';
import '../lightning_invoices.dart';
import '../nostr_posts.dart';
import 'cashu_card.dart';
import 'l10n.dart';
import 'lightning_card.dart';
import 'markdown.dart';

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

/// [text] with a few words in place of each Cashu token, of each Lightning
/// invoice and of the address of each post.
String nameCards(AppLocalizations l10n, String text) => cutAround(text, [
  for (final (:start, :end, :token) in cashuTokensIn(text))
    (
      start: start,
      end: end,
      shown: l10n.cashuTokenOf(cashuAmount(l10n, token)),
    ),
  for (final (:start, :end, :invoice) in lightningInvoicesIn(text))
    (
      start: start,
      end: end,
      shown: switch (invoiceAmount(l10n, invoice)) {
        final amount? => l10n.lightningInvoiceOf(amount),
        null => l10n.lightningInvoice,
      },
    ),
  for (final (:start, :end, :kind, address: _) in postsIn(text))
    (start: start, end: end, shown: l10n.nostrPost(kind.name)),
], (words) => words).join();

/// [text] as it shows where no card does, with the names [nameOf] gives in
/// place of the addresses of people, and a word in place of those of images and
/// videos.
String wordsOf(
  AppLocalizations l10n,
  String text,
  String Function(String pubkey) nameOf,
) => plainTextOf(
  nameCards(l10n, text),
  nameOf,
  fileOf: (link) => _mediaAt(l10n, link),
);

/// What [link] leads to by its extension alone, since its site is not asked.
String? _mediaAt(AppLocalizations l10n, Uri link) =>
    switch (lookupMimeType(link.path)) {
      // .ts, which is TypeScript more often than a film
      null || 'video/mp2t' => null,
      final type when type.startsWith('image/') => l10n.image,
      final type when type.startsWith('video/') => l10n.video,
      _ => null,
    };
