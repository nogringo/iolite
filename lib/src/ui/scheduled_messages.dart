import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/file_transfer.dart';
import '../chat/models.dart';
import '../chat/scheduled.dart';
import '../chat/scheduler_client.dart';
import 'cashu_card.dart';
import 'file_widgets.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'markdown.dart';
import 'menu_item.dart';
import 'scheduler_dialog.dart';

/// When [entry] goes out, or what keeps it from going out.
String _statusOf(
  BuildContext context,
  ChatService chat,
  ScheduledMessage entry,
) {
  final l10n = context.l10n;
  if (entry.isWithdrawing) {
    return l10n.scheduleTakingBack(schedulerNames(chat, entry.holders));
  }
  if (entry.refusal case final reason?) {
    return reason.isEmpty
        ? l10n.scheduleDropped
        : l10n.scheduleDroppedBecause(reason);
  }
  final at = DateTime.fromMillisecondsSinceEpoch(entry.at * 1000);
  return l10n.scheduledFor(
    MaterialLocalizations.of(context).formatMediumDate(at),
    TimeOfDay.fromDateTime(at).format(context),
  );
}

/// What stands for the message of [entry]: its text, or what its file is.
String scheduledExcerpt(
  AppLocalizations l10n,
  ChatService chat,
  ScheduledMessage entry,
) => switch (entry.message.file) {
  final file? => fileLabel(l10n, file),
  null => plainTextOf(nameCashuTokens(l10n, chat.textOf(entry.message))),
};

/// Asks when what the user wrote goes out, and closes once [onSchedule] left
/// it with the schedulers. What it throws is shown, and the dialog stays open.
class ScheduleDialog extends StatefulWidget {
  final ChatService chat;
  final Conversation conversation;

  /// The time to start from.
  final DateTime? at;

  /// Whether a file goes with it, which the user can stop on its way to the
  /// servers.
  final bool hasFile;
  final Future<void> Function(DateTime at, FileTransfer transfer) onSchedule;

  const ScheduleDialog({
    super.key,
    required this.chat,
    required this.conversation,
    required this.onSchedule,
    this.hasFile = false,
    this.at,
  });

  @override
  State<ScheduleDialog> createState() => _ScheduleDialogState();
}

class _ScheduleDialogState extends State<ScheduleDialog> {
  /// A scheduler takes nothing more than a year ahead.
  static const _furthest = Duration(days: 364);

  static final _rowShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(12),
  );

  late DateTime _at = switch (widget.at) {
    final at? when at.isAfter(DateTime.now()) => at,
    _ => _tomorrowMorning(),
  };

  /// Not null while what the user wrote is being left.
  FileTransfer? _transfer;
  String? _error;

  bool get _sending => _transfer != null;

  static DateTime _tomorrowMorning() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day + 1, 9);
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: _at.isBefore(now) ? now : _at,
      firstDate: now,
      lastDate: now.add(_furthest),
    );
    if (date != null) _setTime(date, TimeOfDay.fromDateTime(_at));
  }

  Future<void> _pickTime() async {
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_at),
    );
    if (time != null) _setTime(_at, time);
  }

  void _setTime(DateTime date, TimeOfDay time) {
    if (!mounted) return;
    setState(() {
      _error = null;
      _at = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    });
  }

  Future<void> _submit() async {
    final l10n = context.l10n;
    if (!_at.isAfter(DateTime.now())) {
      return setState(() => _error = l10n.schedulePast);
    }
    final transfer = FileTransfer();
    setState(() {
      _transfer = transfer;
      _error = null;
    });
    var isStopped = false;
    String? error;
    try {
      await widget.onSchedule(_at, transfer);
    } on ScheduleException catch (e) {
      error = scheduleProblemText(l10n, e);
    } on ChatFileException catch (e) {
      isStopped = e.problem == ChatFileProblem.stopped;
      if (!isStopped) error = fileProblemText(l10n, e.problem, e.details);
    } on Exception catch (e) {
      error = l10n.notScheduled('$e');
    }
    if (!mounted) return;
    setState(() {
      _transfer = null;
      _error = error;
    });
    if (error == null && !isStopped) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final chat = widget.chat;
    final toSelf = widget.conversation.othersThan(chat.me).contains(chat.me);
    return PopScope(
      canPop: !_sending,
      child: AlertDialog(
        title: Text(l10n.sendLater),
        // the rows light up past their text, which stays in line with the title
        contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 24),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(
                  shape: _rowShape,
                  leading: const Icon(Icons.event),
                  title: Text(l10n.date),
                  subtitle: Text(
                    MaterialLocalizations.of(context).formatFullDate(_at),
                  ),
                  onTap: _sending ? null : _pickDate,
                ),
                ListTile(
                  shape: _rowShape,
                  leading: const Icon(Icons.schedule),
                  title: Text(l10n.time),
                  subtitle: Text(TimeOfDay.fromDateTime(_at).format(context)),
                  onTap: _sending ? null : _pickTime,
                ),
                if (!toSelf)
                  ListenableBuilder(
                    listenable: chat,
                    builder: (context, _) => ListTile(
                      shape: _rowShape,
                      leading: const Icon(Icons.cloud_queue),
                      title: Text(l10n.schedulers(chat.schedulers.length)),
                      subtitle: Text(
                        schedulerNames(chat, chat.schedulers),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: _sending
                          ? null
                          : () => showSchedulersDialog(context, chat),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ListenableBuilder(
                        listenable: chat,
                        builder: (_, _) => Text(
                          toSelf
                              ? l10n.scheduleNoteToSelf
                              : l10n.scheduleNote(chat.schedulers.length),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (_error case final error?) ...[
                        const SizedBox(height: 12),
                        ErrorText(error),
                      ],
                      if (_transfer case final transfer?) ...[
                        const SizedBox(height: 12),
                        ValueListenableBuilder(
                          valueListenable: transfer,
                          builder: (_, value, _) => LinearProgressIndicator(
                            value: value,
                            semanticsLabel: l10n.working,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: switch (_transfer) {
              null => () => Navigator.of(context).pop(),
              final transfer => widget.hasFile ? transfer.stop : null,
            },
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: _sending ? null : _submit,
            child: Text(l10n.schedule),
          ),
        ],
      ),
    );
  }
}

/// Above the field where one types, what the conversation still has to send.
class ScheduledBar extends StatelessWidget {
  final ChatService chat;

  /// At least one, the next one first.
  final List<ScheduledMessage> entries;
  final VoidCallback onTap;

  const ScheduledBar({
    super.key,
    required this.chat,
    required this.entries,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final next = entries.first;
    final isRefused = entries.any(
      (entry) => entry.refusal != null && !entry.isWithdrawing,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Material(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Icon(
                  isRefused ? Icons.error_outline : Icons.schedule_send,
                  size: 18,
                  color: isRefused ? scheme.error : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entries.length == 1
                            ? _statusOf(context, chat, next)
                            : context.l10n.scheduledCount(entries.length),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        scheduledExcerpt(context.l10n, chat, next),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The messages of a conversation that did not go out yet.
class ScheduledDialog extends StatelessWidget {
  final ChatService chat;
  final Conversation conversation;

  /// Null where [entry] cannot be changed now.
  final VoidCallback? Function(ScheduledMessage entry) onEdit;
  final ValueChanged<ScheduledMessage> onDelete;

  const ScheduledDialog({
    super.key,
    required this.chat,
    required this.conversation,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.scheduledMessages),
    contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
    content: SizedBox(
      width: 420,
      child: ListenableBuilder(
        listenable: chat,
        builder: (context, _) {
          final entries = chat.scheduledIn(conversation);
          if (entries.isEmpty) {
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(context.l10n.noMessages),
            );
          }
          return ListView(
            shrinkWrap: true,
            children: [for (final entry in entries) _tile(context, entry)],
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.close),
      ),
    ],
  );

  Widget _tile(BuildContext context, ScheduledMessage entry) {
    final l10n = context.l10n;
    final isRefused = entry.refusal != null && !entry.isWithdrawing;
    return ListTile(
      key: ValueKey(entry.id),
      contentPadding: const EdgeInsets.only(left: 16),
      title: Text(
        scheduledExcerpt(l10n, chat, entry),
        maxLines: 4,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        _statusOf(context, chat, entry),
        style: isRefused
            ? TextStyle(color: Theme.of(context).colorScheme.error)
            : null,
      ),
      trailing: entry.isWithdrawing
          ? null
          : PopupMenuButton<VoidCallback>(
              tooltip: l10n.messageActions,
              onSelected: (action) => action(),
              itemBuilder: (_) => [
                if (onEdit(entry) case final edit?)
                  MenuItem(
                    value: () {
                      Navigator.of(context).pop();
                      edit();
                    },
                    child: Text(l10n.edit),
                  ),
                MenuItem(
                  value: () {
                    if (chat.scheduledIn(conversation).length == 1) {
                      Navigator.of(context).pop();
                    }
                    onDelete(entry);
                  },
                  destroys: true,
                  child: Text(l10n.delete),
                ),
              ],
            ),
    );
  }
}
