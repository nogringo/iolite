import 'dart:async';

import 'package:collection/collection.dart' show IterableExtension;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../cashu_tokens.dart';
import '../chat/cashu_checks.dart';
import '../chat/chat_service.dart';
import '../chat/models.dart';
import '../lightning_invoices.dart';
import '../link_previews.dart';
import '../nostr_posts.dart';
import '../profiles.dart';
import 'cashu_card.dart';
import 'emoji_choice.dart';
import 'file_widgets.dart';
import 'l10n.dart';
import 'lightning_card.dart';
import 'link_preview_card.dart';
import 'link_text.dart';
import 'markdown.dart';
import 'menu_item.dart';
import 'message_cards.dart';
import 'message_menu.dart';
import 'message_reactions.dart';
import 'message_times.dart';
import 'post_card.dart';
import 'profile_widgets.dart';
import 'theme.dart';

/// What stands for [message] where it is quoted, on one line.
String excerptOf(
  AppLocalizations l10n,
  ChatService chat,
  Profiles profiles,
  ChatMessage message,
) => switch (message.file) {
  final file? => fileLabel(l10n, file),
  null => wordsOf(
    l10n,
    chat.textOf(message),
    profiles.nameOf,
  ).replaceAll(RegExp(r'\s+'), ' ').trim(),
};

/// The message a bubble answers, at its top.
class _Quote extends StatelessWidget {
  /// What it says on one line, null when this device does not hold it.
  final String? excerpt;

  /// Who wrote it, as the user reads it.
  final String who;
  final Color foreground;

  /// Goes to it.
  final VoidCallback? onTap;

  const _Quote({
    required this.excerpt,
    required this.who,
    required this.foreground,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final faded = foreground.withValues(alpha: 0.8);
    final excerpt = this.excerpt;
    final quote = Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.only(left: 8),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: faded, width: 3)),
      ),
      child: excerpt == null
          ? Text(
              l10n.answeredMessageUnavailable,
              style: TextStyle(
                color: faded,
                fontSize: 13,
                fontStyle: FontStyle.italic,
              ),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  who,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: foreground,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  excerpt,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: faded, fontSize: 13, height: 1.3),
                ),
              ],
            ),
    );
    if (onTap == null) return quote;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: quote,
      ),
    );
  }
}

class MessageBubble extends StatelessWidget {
  final ChatMessage message;
  final bool mine;
  final bool showSender;
  final bool startsGroup;
  final bool announce;

  /// Whether a search opened the conversation at this message.
  final bool found;
  final bool loadsImage;

  /// Where the page the text names is described from, null to show no
  /// preview: its site learns who reads it, as the server of an image does.
  final LinkPreviews? previews;

  /// Who reacted, by emoji.
  final Map<String, Set<String>> reactions;

  /// The message this one answers, null when it answers none or this device
  /// does not hold it.
  final ChatMessage? answered;

  /// Whether its sender changed its text.
  final bool edited;

  /// Gives a reaction or takes it back. Null where the user cannot send one.
  final void Function(String emoji)? onReact;

  /// Goes to the message this one answers.
  final void Function(ChatMessage answered) onShowAnswered;
  final void Function(Uri uri) onOpenLink;

  /// Opens a wallet. Null for what the user sent: others pay it.
  final void Function(LightningInvoice invoice)? onPay;

  /// Makes this message the one the next answers, sends it to another
  /// conversation, gives it another text, or deletes it. Null where the user
  /// cannot.
  final VoidCallback? onReply, onForward, onEdit, onDelete;

  /// Whether one may ask who reacted.
  final bool isGroup;
  final ChatService chat;
  final Profiles profiles;

  const MessageBubble({
    super.key,
    required this.message,
    required this.mine,
    required this.showSender,
    required this.startsGroup,
    required this.announce,
    required this.found,
    required this.loadsImage,
    required this.previews,
    required this.reactions,
    required this.answered,
    required this.edited,
    required this.onReact,
    required this.onShowAnswered,
    required this.onOpenLink,
    required this.onPay,
    required this.onReply,
    required this.onForward,
    required this.onEdit,
    required this.onDelete,
    required this.isGroup,
    required this.chat,
    required this.profiles,
  });

  Future<void> _showReactions(BuildContext context) => showDialog<void>(
    context: context,
    builder: (_) => ReactionsDialog(
      chat: chat,
      profiles: profiles,
      message: message,
      loadsImage: loadsImage,
    ),
  );

  /// Shows the text where a long press and a drag select it.
  Future<void> _selectText(BuildContext context) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.selectText),
      scrollable: true,
      content: SelectableText(chat.textOf(message)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.close),
        ),
      ],
    ),
  );

  /// The pages the text names, once each.
  Set<Uri> get _pages => message.file == null
      ? {
          for (final piece in markdownOf(chat.textOf(message)))
            if (piece.person == null) ?piece.link,
        }
      : const {};

  /// The addresses of the others the text names, by pubkey.
  Map<String, Uri> get _people => {
    if (message.file == null)
      for (final piece in markdownOf(chat.textOf(message)))
        if (piece.person case final person? when person != chat.me)
          person: piece.link!,
  };

  bool get _hasActions =>
      message.file == null ||
      onReply != null ||
      answered != null ||
      (isGroup && reactions.isNotEmpty);

  List<PopupMenuEntry<VoidCallback>> _actions(BuildContext context) => [
    if (onReact case final onReact?)
      QuickReactions(
        given: {
          for (final MapEntry(key: emoji, value: senders) in reactions.entries)
            if (senders.contains(chat.me)) emoji,
        },
        onReact: onReact,
        onPickOther: () async {
          final emoji = await pickEmoji(context);
          if (emoji != null) onReact(emoji);
        },
      ),
    if (onReply != null)
      MenuItem(value: onReply, child: Text(context.l10n.reply)),
    if (onForward != null)
      MenuItem(value: onForward, child: Text(context.l10n.forward)),
    if (answered case final answered?)
      MenuItem(
        value: () => onShowAnswered(answered),
        child: Text(context.l10n.goToAnswered),
      ),
    if (isGroup && reactions.isNotEmpty)
      MenuItem(
        value: () => _showReactions(context),
        child: Text(context.l10n.seeReactions),
      ),
    // a right click takes the place of the menu of the text
    if (message.file == null)
      MenuItem(
        value: () =>
            Clipboard.setData(ClipboardData(text: chat.textOf(message))),
        child: Text(context.l10n.copyText),
      ),
    if (message.file == null && fingerFirst)
      MenuItem(
        value: () => _selectText(context),
        child: Text(context.l10n.selectText),
      ),
    // a keyboard and a screen reader do not reach those in the text
    if (message.file == null) ...[
      for (final (:token, start: _, end: _) in cashuTokensIn(
        chat.textOf(message),
      ).take(3)) ...[
        if (_checkOf(token) case final onCheck?
            when chat.cashuCheckOf(token)?.status != .claimed)
          MenuItem(
            value: onCheck,
            child: Text(
              context.l10n.checkCashuTokenOf(cashuAmount(context.l10n, token)),
            ),
          ),
        MenuItem(
          value: () => Clipboard.setData(ClipboardData(text: token.encoded)),
          child: Text(
            context.l10n.copyCashuTokenOf(cashuAmount(context.l10n, token)),
          ),
        ),
      ],
      for (final (:invoice, start: _, end: _) in lightningInvoicesIn(
        chat.textOf(message),
      ).take(3))
        ..._invoiceActions(context.l10n, invoice),
      for (final (:kind, :address, start: _, end: _) in postsIn(
        chat.textOf(message),
      ).take(3))
        MenuItem(
          value: () => onOpenLink(address),
          child: Text(context.l10n.openNostrPost(kind.name)),
        ),
      for (final MapEntry(:key, :value) in _people.entries.take(3))
        MenuItem(
          value: () => onOpenLink(value),
          child: Text(context.l10n.writeTo(profiles.nameOf(key))),
        ),
    ],
    for (final page in _pages.take(3))
      MenuItem(
        value: () => onOpenLink(page),
        child: Text(context.l10n.openLink(page.host)),
      ),
    if (onEdit != null) MenuItem(value: onEdit, child: Text(context.l10n.edit)),
    if (onDelete != null)
      MenuItem(
        value: onDelete,
        destroys: true,
        child: Text(context.l10n.delete),
      ),
  ];

  /// Asks the mint of [token] whether it was claimed, null when it cannot be.
  VoidCallback? _checkOf(CashuToken token) => CashuChecks.canCheck(token)
      ? () => unawaited(chat.checkCashu(token))
      : null;

  /// What the mints said of the tokens in the text.
  List<CashuCheck> get _cashuChecks => [
    if (message.file == null)
      for (final (:token, start: _, end: _) in cashuTokensIn(
        chat.textOf(message),
      ))
        ?chat.cashuCheckOf(token),
  ];

  List<MenuItem<VoidCallback>> _invoiceActions(
    AppLocalizations l10n,
    LightningInvoice invoice,
  ) {
    final amount = invoiceAmount(l10n, invoice);
    return [
      if (onPay case final onPay? when !invoice.isExpired)
        MenuItem(
          value: () => onPay(invoice),
          child: Text(
            amount == null
                ? l10n.payInvoiceOfAnyAmount
                : l10n.payInvoiceOf(amount),
          ),
        ),
      MenuItem(
        value: () => Clipboard.setData(ClipboardData(text: invoice.encoded)),
        child: Text(
          amount == null ? l10n.copyInvoice : l10n.copyInvoiceOf(amount),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasActions) return _row(context, null);
    return MenuOnHover(items: _actions, opensOnLeft: mine, builder: _row);
  }

  /// Opens the menu at the height where it is right-clicked.
  Widget _withMenu(BuildContext context, MessageMenu menu) =>
      RawGestureDetector(
        gestures: {
          RightClick: GestureRecognizerFactoryWithHandlers<RightClick>(
            RightClick.new,
            (click) => click
              ..overText = message.file == null
              ..onSecondaryTapUp = (details) =>
                  menu.openAt(details.globalPosition.dy),
          ),
        },
        child: _described(context),
      );

  Widget _row(BuildContext context, MessageMenu? menu) {
    final theme = Theme.of(context);
    // the band of an open menu leaves the bubbles as far apart as before
    return Padding(
      padding: EdgeInsets.only(top: startsGroup ? 8 : 0),
      child: ByFinger(
        onLongPress: menu == null ? null : (at) => menu.openAt(at.dy),
        onSwipe: onReply,
        child: ColoredBox(
          color: menu?.isOpen ?? false
              ? theme.colorScheme.primary.withValues(alpha: 0.2)
              : Colors.transparent,
          child: Padding(
            padding: messageMargin.copyWith(top: 1, bottom: 1),
            child: _column(context, theme, menu),
          ),
        ),
      ),
    );
  }

  Widget _column(BuildContext context, ThemeData theme, MessageMenu? menu) =>
      Column(
        crossAxisAlignment: mine
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          if (showSender)
            Padding(
              padding: const EdgeInsets.only(left: 12, bottom: 2),
              child: ExcludeSemantics(
                child: ProfileName(
                  profiles: profiles,
                  pubkey: message.sender,
                  style: theme.textTheme.labelMedium,
                ),
              ),
            ),
          Row(
            key: menu?.anchor,
            mainAxisSize: MainAxisSize.min,
            // by the hour, not lost halfway up a tall bubble
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (mine) ?menu?.button,
              Flexible(
                child: menu == null
                    ? _described(context)
                    : _withMenu(context, menu),
              ),
              if (!mine) ?menu?.button,
            ],
          ),
          if (reactions.isNotEmpty)
            // over the edge of the bubble they are about
            Transform.translate(
              offset: const Offset(0, -6),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Wrap(
                  spacing: 2,
                  runSpacing: 2,
                  alignment: mine ? WrapAlignment.end : WrapAlignment.start,
                  children: [
                    for (final MapEntry(key: emoji, value: senders)
                        in reactions.entries)
                      ReactionChip(
                        emoji: emoji,
                        image: loadsImage ? chat.imageOf(message, emoji) : null,
                        senders: senders,
                        me: chat.me,
                        profiles: isGroup ? profiles : null,
                        onTap: onReact == null ? null : () => onReact!(emoji),
                        onLongPress: isGroup
                            ? () => _showReactions(context)
                            : null,
                      ),
                  ],
                ),
              ),
            ),
        ],
      );

  /// Alignment and color say who wrote a message: a screen reader needs it
  /// in words.
  Widget _described(BuildContext context) => MentionedNames(
    profiles: profiles,
    texts: [
      chat.textOf(message),
      if (answered case final answered?) chat.textOf(answered),
    ],
    builder: _describedWith,
  );

  Widget _describedWith(BuildContext context, bool areNamesRead) =>
      FutureBuilder(
        future: profiles.of(message.sender),
        builder: (context, sender) => FutureBuilder(
          future: answered == null ? null : profiles.of(answered!.sender),
          builder: (context, answeredSender) {
            final l10n = context.l10n;
            String nameOf(String pubkey) =>
                pubkey == chat.me ? l10n.you : profiles.nameOf(pubkey);
            final answered = this.answered;
            final answeredWho = answered == null ? '' : nameOf(answered.sender);
            final excerpt = answered == null
                ? null
                : excerptOf(l10n, chat, profiles, answered);
            final file = message.file;
            final checks = _cashuChecks;
            return Semantics(
              container: true,
              // a file keeps the button that opens it
              excludeSemantics: file == null,
              // once the names are known, or it would be read twice
              liveRegion:
                  // the user waits for what the mint says
                  checks.any((check) => check.at != null) ||
                  announce &&
                      areNamesRead &&
                      sender.connectionState == ConnectionState.done &&
                      (answered == null ||
                          answeredSender.connectionState ==
                              ConnectionState.done),
              label: [
                nameOf(message.sender),
                if (excerpt != null)
                  l10n.inReplyTo(answeredWho, excerpt)
                else if (message.replyTo != null)
                  l10n.answeredMessageUnavailable,
                if (file == null)
                  wordsOf(l10n, chat.textOf(message), profiles.nameOf),
                for (final check in checks) cashuStatus(context, check),
                if (edited) l10n.edited,
                hourOf(context, message.createdAt),
                if (message.expiresAt != null) l10n.disappearingMessage,
              ].join(', '),
              child: _bubble(context, answeredWho, excerpt),
            );
          },
        ),
      );

  Widget _bubble(BuildContext context, String answeredWho, String? excerpt) {
    final scheme = Theme.of(context).colorScheme;
    final (color, foreground) = found
        ? (scheme.tertiaryContainer, scheme.onTertiaryContainer)
        : mine
        ? (scheme.primary, scheme.onPrimary)
        : (scheme.received, scheme.onSurface);
    final content = _content(context, foreground);
    const round = Radius.circular(18);
    const tight = Radius.circular(4);
    // the bubbles of one sender join on their side
    final top = startsGroup ? round : tight;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
        decoration: BoxDecoration(
          color: color,
          borderRadius: mine
              ? BorderRadius.only(
                  topLeft: round,
                  topRight: top,
                  bottomLeft: round,
                  bottomRight: tight,
                )
              : BorderRadius.only(
                  topLeft: top,
                  topRight: round,
                  bottomLeft: tight,
                  bottomRight: round,
                ),
        ),
        child: message.replyTo == null && excerpt == null
            ? content
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(
                    child: _Quote(
                      excerpt: excerpt,
                      who: answeredWho,
                      foreground: foreground,
                      onTap: answered == null
                          ? null
                          : () => onShowAnswered(answered!),
                    ),
                  ),
                  content,
                ],
              ),
      ),
    );
  }

  Widget _content(BuildContext context, Color foreground) {
    final hour = _hour(context, foreground);
    if (message.file != null) {
      return _beside(
        FileContent(
          chat: chat,
          message: message,
          foreground: foreground,
          loadsImage: loadsImage,
        ),
        hour,
      );
    }
    final previews = this.previews;
    final page = previews == null ? null : _pages.firstOrNull;
    if (previews == null || page == null) {
      return _arranged(_parts(foreground), hour);
    }
    return FutureBuilder(
      future: previews.of(page),
      initialData: previews.known(page),
      builder: (context, found) {
        final preview = found.data;
        if (preview == null) return _arranged(_parts(foreground), hour);
        final shown = _shownFor(page, preview, foreground);
        final address = preview.isFile ? _addressAlone(page) : null;
        return _arranged(
          address == null
              ? [..._parts(foreground), shown]
              : _parts(foreground, (
                  start: address.start,
                  end: address.end,
                  shown: shown,
                )),
          hour,
        );
      },
    );
  }

  Widget _shownFor(Uri page, LinkPreview preview, Color foreground) =>
      switch (preview) {
        LinkPreview(:final mimeType?, :final image?) => LinkedImage(
          bytes: image,
          mimeType: mimeType,
          name: 'iolite-${message.id.substring(0, 8)}',
          foreground: foreground,
        ),
        _ => LinkPreviewCard(
          preview: preview,
          foreground: foreground,
          onOpen: () => onOpenLink(page),
        ),
      };

  /// Where the text has the address of [page] with nothing against it, such as
  /// the marks of a link or of code, which would stay without it.
  TextLink? _addressAlone(Uri page) {
    final text = chat.textOf(message);
    bool isSpace(int at) =>
        at < 0 || at >= text.length || text[at].trim().isEmpty;
    return linksIn(text)
        .where((link) => link.uri == page)
        .where((link) => isSpace(link.start - 1) && isSpace(link.end))
        .firstOrNull;
  }

  /// The text, cut around the Cashu tokens, the Lightning invoices, the
  /// addresses of posts and [file], which show as cards.
  List<Widget> _parts(
    Color foreground, [
    ({int start, int end, Widget shown})? file,
  ]) {
    final text = chat.textOf(message);
    Widget words(String text) => LinkText(
      text,
      style: TextStyle(color: foreground, fontSize: 15, height: 1.4),
      onOpen: onOpenLink,
      nameOf: profiles.nameOf,
      emojis: loadsImage ? customEmojisOf(message.rumor) : const {},
      selectable: !fingerFirst,
    );
    final cards = <({int start, int end, Widget? shown})>[
      ?file,
      for (final (:start, :end, :token) in cashuTokensIn(text))
        (
          start: start,
          end: end,
          shown: CashuCard(
            token: token,
            foreground: foreground,
            check: chat.cashuCheckOf(token),
            onCheck: _checkOf(token),
          ),
        ),
      for (final (:start, :end, :invoice) in lightningInvoicesIn(text))
        (
          start: start,
          end: end,
          shown: LightningCard(
            invoice: invoice,
            foreground: foreground,
            onPay: onPay == null ? null : () => onPay!(invoice),
          ),
        ),
      for (final (:start, :end, :kind, :address) in postsIn(text))
        (
          start: start,
          end: end,
          shown: PostCard(
            kind: kind,
            foreground: foreground,
            onOpen: () => onOpenLink(address),
          ),
        ),
    ];
    if (cards.isEmpty) return [words(text)];
    return cutAround(text, cards, (between) {
      final trimmed = between.trim();
      return trimmed.isEmpty ? null : words(trimmed);
    }).nonNulls.toList();
  }

  Widget _arranged(List<Widget> parts, Widget hour) =>
      parts.length == 1 &&
          (parts.single is LinkText || parts.single is LinkedImage)
      ? _beside(parts.single, hour)
      : _stacked(parts, hour);

  Widget _stacked(List<Widget> parts, Widget hour) => SizedBox(
    width: parts.length == 1 ? 280 : 400,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (at, part) in parts.indexed) ...[
          if (at > 0) const SizedBox(height: 6),
          part,
        ],
        const SizedBox(height: 4),
        Align(alignment: Alignment.centerRight, child: hour),
      ],
    ),
  );

  Widget _beside(Widget content, Widget hour) => Wrap(
    alignment: WrapAlignment.end,
    crossAxisAlignment: WrapCrossAlignment.end,
    spacing: 10,
    children: [content, hour],
  );

  Widget _hour(BuildContext context, Color foreground) {
    final style = TextStyle(
      color: foreground.withValues(alpha: 0.8),
      fontSize: 11,
    );
    return ExcludeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (edited) ...[
            Text(context.l10n.edited, style: style),
            const SizedBox(width: 4),
          ],
          if (message.expiresAt != null) ...[
            Icon(Icons.timer_outlined, size: 12, color: style.color),
            const SizedBox(width: 3),
          ],
          Text(hourOf(context, message.createdAt), style: style),
        ],
      ),
    );
  }
}
