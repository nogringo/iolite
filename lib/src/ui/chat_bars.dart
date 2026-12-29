import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/models.dart';
import '../profiles.dart';
import 'delivery_note.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'media_types.dart';
import 'profile_widgets.dart';

/// What the user should know before they write, where they would.
class ComposerBar extends StatelessWidget {
  final Widget text;
  final Widget? action;

  const ComposerBar({super.key, required this.text, required this.action});

  @override
  Widget build(BuildContext context) => Container(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    padding: const EdgeInsets.fromLTRB(18, 12, 8, 12),
    child: Row(
      children: [
        Expanded(child: text),
        ?action,
      ],
    ),
  );
}

/// Says that [pubkeys] get no message, and why once asked.
class UnreachableBar extends StatefulWidget {
  final Profiles profiles;
  final Set<String> pubkeys;
  final bool isGroup;

  /// Whether nobody else is in the conversation.
  final bool isEveryone;
  final Future<void> Function() onTryAgain;

  const UnreachableBar({
    super.key,
    required this.profiles,
    required this.pubkeys,
    required this.isGroup,
    required this.isEveryone,
    required this.onTryAgain,
  });

  @override
  State<UnreachableBar> createState() => _UnreachableBarState();
}

class _UnreachableBarState extends State<UnreachableBar> {
  static const _besideFrom = 480.0;

  var _isDetailed = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final text = Semantics(
      liveRegion: true,
      child: !widget.isEveryone
          ? Names(
              profiles: widget.profiles,
              pubkeys: widget.pubkeys,
              builder: (names) => Text(l10n.membersUnreachable(names)),
            )
          : Text(switch ((widget.isGroup, _isDetailed)) {
              (false, false) => l10n.cannotWriteToPerson,
              (false, true) => l10n.personUnreachable,
              (true, false) => l10n.cannotWriteToGroup,
              (true, true) => l10n.groupUnreachable,
            }),
    );
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.isEveryone && !_isDetailed)
          TextButton(
            onPressed: () => setState(() => _isDetailed = true),
            child: Text(l10n.details),
          ),
        TryAgainButton(onPressed: widget.onTryAgain),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxWidth >= _besideFrom
          ? ComposerBar(text: text, action: actions)
          : ComposerBar(
              text: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  text,
                  Align(alignment: Alignment.centerRight, child: actions),
                ],
              ),
              action: null,
            ),
    );
  }
}

/// Says that [pubkeys] may miss the messages, and why once asked.
class UnannouncedBar extends StatefulWidget {
  final Profiles profiles;
  final Set<String> pubkeys;
  final bool isGroup;

  const UnannouncedBar({
    super.key,
    required this.profiles,
    required this.pubkeys,
    required this.isGroup,
  });

  @override
  State<UnannouncedBar> createState() => _UnannouncedBarState();
}

class _UnannouncedBarState extends State<UnannouncedBar> {
  var _isDetailed = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ComposerBar(
      text: Semantics(
        liveRegion: true,
        child: !widget.isGroup
            ? Text(
                _isDetailed
                    ? l10n.personUnannounced
                    : l10n.personMayMissMessages,
              )
            : Names(
                profiles: widget.profiles,
                pubkeys: widget.pubkeys,
                builder: (names) => Text(
                  _isDetailed
                      ? l10n.membersUnannounced(names)
                      : l10n.membersMayMissMessages(names),
                ),
              ),
      ),
      action: _isDetailed
          ? null
          : TextButton(
              onPressed: () => setState(() => _isDetailed = true),
              child: Text(l10n.details),
            ),
    );
  }
}

/// What to do of a conversation strangers started.
class RequestBar extends StatelessWidget {
  final String text;

  /// Null when none of them is on the allowlist.
  final String? reputation;

  /// Null where the user cannot, or where there is not one account to block.
  final VoidCallback? onDelete, onBlock, onAccept;

  const RequestBar({
    super.key,
    required this.text,
    required this.reputation,
    required this.onDelete,
    required this.onBlock,
    required this.onAccept,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: scheme.surfaceContainerLow,
      padding: const EdgeInsets.fromLTRB(18, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text),
          if (reputation case final reputation?) ...[
            const SizedBox(height: 8),
            Text(reputation),
            Details(l10n.allowlistDetails),
          ],
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              spacing: 4,
              children: [
                TextButton(
                  style: TextButton.styleFrom(foregroundColor: scheme.error),
                  onPressed: onDelete,
                  child: Text(l10n.delete),
                ),
                if (onBlock != null)
                  TextButton(onPressed: onBlock, child: Text(l10n.block)),
                FilledButton(onPressed: onAccept, child: Text(l10n.accept)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// In the place of the field while the microphone is open.
class RecordingBar extends StatefulWidget {
  final VoidCallback onDiscard;
  final VoidCallback onSend;

  /// It lasts as long as it may.
  final VoidCallback onFull;

  const RecordingBar({
    super.key,
    required this.onDiscard,
    required this.onSend,
    required this.onFull,
  });

  static const _longest = Duration(minutes: 10);

  @override
  State<RecordingBar> createState() => _RecordingBarState();
}

class _RecordingBarState extends State<RecordingBar> {
  final _elapsed = Stopwatch()..start();
  late final Timer _ticks;

  @override
  void initState() {
    super.initState();
    _ticks = Timer.periodic(const Duration(seconds: 1), (ticks) {
      setState(() {});
      if (_elapsed.elapsed < RecordingBar._longest) return;
      ticks.cancel();
      widget.onFull();
    });
  }

  @override
  void dispose() {
    _ticks.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): widget.onDiscard,
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 12, 12),
        child: Row(
          children: [
            IconButton(
              tooltip: l10n.discardRecording,
              icon: const Icon(Icons.delete_outline),
              onPressed: widget.onDiscard,
            ),
            const SizedBox(width: 8),
            Icon(Icons.mic, color: scheme.error, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Semantics(liveRegion: true, child: Text(l10n.recording)),
            ),
            ExcludeSemantics(
              child: Text(
                formatDuration(_elapsed.elapsed),
                style: const TextStyle(
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(width: 12),
            IconButton.filled(
              autofocus: true,
              tooltip: l10n.send,
              icon: const Icon(Icons.arrow_upward),
              onPressed: widget.onSend,
            ),
          ],
        ),
      ),
    );
  }
}

/// The message the next one answers, above the field where it is typed.
class ReplyBar extends StatelessWidget {
  final ChatMessage message;
  final String excerpt;
  final bool mine;
  final Profiles profiles;
  final VoidCallback onCancel;

  const ReplyBar({
    super.key,
    required this.message,
    required this.excerpt,
    required this.mine,
    required this.profiles,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.fromLTRB(12, 4, 0, 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            Icons.reply,
            size: 18,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FutureBuilder(
                  future: profiles.of(message.sender),
                  builder: (context, _) => Text(
                    mine
                        ? l10n.replyingToYourself
                        : l10n.replyingTo(profiles.nameOf(message.sender)),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Text(excerpt, maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          IconButton(
            tooltip: l10n.cancelReply,
            icon: const Icon(Icons.close),
            onPressed: onCancel,
          ),
        ],
      ),
    );
  }
}
