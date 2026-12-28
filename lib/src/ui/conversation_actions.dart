import 'dart:async';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/models.dart';
import '../profiles.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'menu_item.dart';
import 'message_times.dart';
import 'moderation.dart';

const _timers = [300, 3600, 86400, 604800, 2419200];

/// Sets after how long what the user sends to a conversation disappears.
Future<void> pickDisappearAfter(
  BuildContext context,
  ChatService chat,
  String conversationId,
) async {
  final l10n = context.l10n;
  final current = chat.disappearAfter(conversationId);
  final picked = await showDialog<int>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(l10n.disappearingMessages),
      children: [
        for (final seconds in [0, ..._timers])
          ListTile(
            selected: seconds == current,
            selectedTileColor: Colors.transparent,
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(
              seconds == 0 ? l10n.disappearOff : formatTimer(l10n, seconds),
            ),
            trailing: seconds == current ? const Icon(Icons.check) : null,
            onTap: () => Navigator.of(context).pop(seconds),
          ),
      ],
    ),
  );
  if (picked != null) chat.setDisappearAfter(conversationId, picked);
}

const _muteFor = [
  Duration(hours: 1),
  Duration(hours: 8),
  Duration(days: 1),
  Duration(days: 7),
];

/// The entry of a menu that silences the notifications of [conversationId],
/// for as long as the user picks, or that lets them ring again.
MenuItem<VoidCallback> muteAction(
  BuildContext context, {
  required ChatService chat,
  required String conversationId,
}) {
  final l10n = context.l10n;
  if (chat.isMuted(conversationId)) {
    return MenuItem(
      enabled: chat.canWrite,
      value: () => chat.unmute(conversationId),
      child: Text(l10n.unmute),
    );
  }
  Future<void> pick() async {
    final picked = await showDialog<({Duration? duration})>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(l10n.mute),
        children: [
          for (final duration in [..._muteFor, null])
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(
                duration == null
                    ? l10n.muteForGood
                    : formatTimer(l10n, duration.inSeconds),
              ),
              onTap: () => Navigator.of(context).pop((duration: duration)),
            ),
        ],
      ),
    );
    if (picked != null) chat.mute(conversationId, duration: picked.duration);
  }

  return MenuItem(enabled: chat.canWrite, value: pick, child: Text(l10n.mute));
}

/// A crossed bell, which says until when the notifications of a
/// conversation are silent.
class MutedMark extends StatelessWidget {
  final ChatService chat;
  final String conversationId;
  final double size;

  const MutedMark({
    super.key,
    required this.chat,
    required this.conversationId,
    this.size = 16,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final label = switch (chat.mutedUntil(conversationId)) {
      null => l10n.muted,
      final until => l10n.mutedUntil(_untilText(context, until)),
    };
    return Tooltip(
      message: label,
      child: Icon(
        Icons.notifications_off_outlined,
        size: size,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }

  static String _untilText(BuildContext context, int seconds) {
    final hour = hourOf(context, seconds);
    final at = dateOf(seconds);
    if (DateUtils.isSameDay(at, DateTime.now())) return hour;
    final locale = Localizations.localeOf(context).toString();
    return '${DateFormat.MMMEd(locale).format(at)} $hour';
  }
}

/// Name and members of the group [conversation], as the entries of a menu
/// whose value is called once picked.
List<PopupMenuEntry<VoidCallback>> groupActions(
  BuildContext context, {
  required ChatService chat,
  required Profiles profiles,
  required Conversation conversation,
}) => [
  MenuItem(
    enabled: chat.canWrite,
    value: () => showDialog<void>(
      context: context,
      builder: (_) => GroupNameDialog(chat: chat, conversation: conversation),
    ),
    child: Text(context.l10n.nameGroup),
  ),
  MenuItem(
    value: () => showDialog<void>(
      context: context,
      builder: (_) => MembersDialog(
        chat: chat,
        profiles: profiles,
        conversation: conversation,
      ),
    ),
    child: Text(context.l10n.members),
  ),
];

/// Names a group for every member.
class GroupNameDialog extends StatefulWidget {
  final ChatService chat;
  final Conversation conversation;

  const GroupNameDialog({
    super.key,
    required this.chat,
    required this.conversation,
  });

  @override
  State<GroupNameDialog> createState() => _GroupNameDialogState();
}

class _GroupNameDialogState extends State<GroupNameDialog> {
  late final _name = TextEditingController(
    text: widget.chat.subjectOf(widget.conversation),
  );
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_sending) return;
    final l10n = context.l10n;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.chat.setSubject(widget.conversation, _name.text);
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = l10n.notSent('$e');
      });
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.nameGroup),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              inputFormatters: [LengthLimitingTextInputFormatter(80)],
              decoration: InputDecoration(
                labelText: l10n.groupName,
                helperText: l10n.groupNameHelper,
                helperMaxLines: 3,
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              ErrorText(_error!),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _sending ? null : _submit,
          child: Text(l10n.save),
        ),
      ],
    );
  }
}
