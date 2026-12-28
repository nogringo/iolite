import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/models.dart';
import '../profiles.dart';
import 'custom_emoji.dart';
import 'l10n.dart';
import 'profile_widgets.dart';

String _reactionTooltip(AppLocalizations l10n, String emoji, bool given) =>
    given ? l10n.removeReaction(emoji) : l10n.reactWith(emoji);

/// The reactions a tap gives, at the top of the menu of a message.
class QuickReactions extends PopupMenuEntry<VoidCallback> {
  static const _emojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];

  /// Those the user already gave to the message.
  final Set<String> given;
  final void Function(String emoji) onReact;

  /// Opens the choice of every emoji, once the menu is closed.
  final VoidCallback onPickOther;

  const QuickReactions({
    super.key,
    required this.given,
    required this.onReact,
    required this.onPickOther,
  });

  @override
  double get height => 48;

  @override
  bool represents(VoidCallback? value) => false;

  @override
  State<QuickReactions> createState() => _QuickReactionsState();
}

class _QuickReactionsState extends State<QuickReactions> {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        // a menu rounds its width up to a step of 56
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          for (final emoji in QuickReactions._emojis)
            IconButton(
              tooltip: _reactionTooltip(
                context.l10n,
                emoji,
                widget.given.contains(emoji),
              ),
              // seven fit the width of a menu
              constraints: const BoxConstraints.tightFor(width: 36, height: 40),
              padding: EdgeInsets.zero,
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                backgroundColor: widget.given.contains(emoji)
                    ? scheme.primaryContainer
                    : null,
              ),
              icon: Text(emoji, style: const TextStyle(fontSize: 20)),
              onPressed: () =>
                  Navigator.of(context)
                      .pop<VoidCallback>(() => widget.onReact(emoji)),
            ),
          IconButton(
            tooltip: context.l10n.otherReactions,
            constraints: const BoxConstraints.tightFor(width: 36, height: 40),
            padding: EdgeInsets.zero,
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: const Icon(Icons.add_reaction_outlined, size: 22),
            onPressed: () =>
                Navigator.of(context).pop<VoidCallback>(widget.onPickOther),
          ),
        ],
      ),
    );
  }
}

/// A reaction under a message, with how many gave it. A tap gives it too, or
/// takes back the one of the user.
class ReactionChip extends StatelessWidget {
  final String emoji;

  /// What [emoji] stands for, when it is a custom emoji (NIP-30).
  final Uri? image;
  final Set<String> senders;
  final String me;

  /// Null between two, where one knows who reacted.
  final Profiles? profiles;
  final VoidCallback? onTap, onLongPress;

  const ReactionChip({
    super.key,
    required this.emoji,
    required this.image,
    required this.senders,
    required this.me,
    required this.profiles,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final profiles = this.profiles;
    if (profiles == null) return _chip(context, '');
    return Names(
      profiles: profiles,
      pubkeys: senders.where((sender) => sender != me),
      builder: (names) => _chip(
        context,
        [
          if (names.isNotEmpty) names,
          if (senders.contains(me)) context.l10n.you,
        ].join(', '),
      ),
    );
  }

  Widget _chip(BuildContext context, String names) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    final count = senders.length;
    final given = senders.contains(me);
    final style = TextStyle(
      fontSize: 13,
      color: given ? scheme.onPrimaryContainer : scheme.onSurface,
    );
    return Tooltip(
      message: [
        if (names.isNotEmpty) names,
        if (onTap != null) _reactionTooltip(l10n, emoji, given),
      ].join('\n'),
      // a long press shows who reacted
      triggerMode: TooltipTriggerMode.manual,
      excludeFromSemantics: true,
      child: Semantics(
        container: true,
        button: onTap != null,
        onTap: onTap,
        onLongPress: onLongPress,
        onLongPressHint: onLongPress == null ? null : l10n.seeReactions,
        excludeSemantics: true,
        label: [
          l10n.reactionCount(emoji, count),
          if (names.isNotEmpty) names else if (given) l10n.youReacted,
        ].join(', '),
        child: Material(
          color: given ? scheme.primaryContainer : scheme.surfaceContainerHigh,
          // a rim, where it lies over the bubble
          shape: StadiumBorder(
            side: BorderSide(color: scheme.surface, width: 2),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            onLongPress: onLongPress,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: switch (image) {
                  null => Text(
                    count > 1 ? '$emoji $count' : emoji,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                  final image => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CustomEmoji(emoji, image, size: 18, style: style),
                      if (count > 1) Text(' $count', style: style),
                    ],
                  ),
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Who reacted to a message, and how.
class ReactionsDialog extends StatelessWidget {
  final ChatService chat;
  final Profiles profiles;
  final ChatMessage message;

  /// Whether a custom emoji shows its image.
  final bool loadsImage;

  const ReactionsDialog({
    super.key,
    required this.chat,
    required this.profiles,
    required this.message,
    required this.loadsImage,
  });

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.reactions),
    contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
    content: SizedBox(
      width: 420,
      child: ListenableBuilder(
        listenable: chat,
        builder: (context, _) => ListView(
          shrinkWrap: true,
          children: [
            for (final MapEntry(key: emoji, value: senders)
                in chat.reactionsOf(message).entries)
              for (final sender in senders)
                ListTile(
                  leading: Avatar(
                    chat: chat,
                    profiles: profiles,
                    pubkey: sender,
                  ),
                  title: sender == chat.me
                      ? Text(context.l10n.you)
                      : ProfileName(profiles: profiles, pubkey: sender),
                  trailing: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: switch (loadsImage
                        ? chat.imageOf(message, emoji)
                        : null) {
                      null => Text(
                        emoji,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 20),
                      ),
                      final image => CustomEmoji(
                        emoji,
                        image,
                        size: 24,
                        style: const TextStyle(fontSize: 20),
                      ),
                    },
                  ),
                ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.close),
      ),
    ],
  );
}
