import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/models.dart';
import '../profiles.dart';
import 'centered_scroll.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'profile_widgets.dart';
import 'theme.dart';

Future<void> _report(
  BuildContext context,
  ChatService chat,
  Profiles profiles,
  String pubkey,
  VoidCallback? onRemoved,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final l10n = context.l10n;
  var removed = false;
  final reported = await showDialog<bool>(
    context: context,
    builder: (_) => _ReportDialog(
      chat: chat,
      profiles: profiles,
      pubkey: pubkey,
      onRemoved: () => removed = true,
    ),
  );
  if (reported ?? false) {
    messenger.showSnackBar(SnackBar(content: Text(l10n.accountReported)));
  }
  if (removed) onRemoved?.call();
}

/// Blocks [pubkey]. When there is a conversation with them, the user first
/// says whether it is deleted, and [onRemoved] is called if it was.
Future<void> blockAccount(
  BuildContext context, {
  required ChatService chat,
  required String pubkey,
  VoidCallback? onRemoved,
}) async {
  final conversation = chat.heldWith(pubkey);
  if (conversation == null) return chat.setBlocked(pubkey, true);
  final removed = await showDialog<bool>(
    context: context,
    builder: (_) =>
        _BlockDialog(chat: chat, pubkey: pubkey, conversation: conversation),
  );
  if (removed ?? false) onRemoved?.call();
}

/// Report and block for [pubkey], as the entries of a menu whose value is
/// called once picked. [onRemoved] is called when the conversation with them
/// was deleted on the way.
List<PopupMenuEntry<VoidCallback>> accountActions(
  BuildContext context, {
  required ChatService chat,
  required Profiles profiles,
  required String pubkey,
  VoidCallback? onRemoved,
}) {
  final blocked = chat.isBlocked(pubkey);
  final l10n = context.l10n;
  return [
    PopupMenuItem(
      value: () => _report(context, chat, profiles, pubkey, onRemoved),
      child: Text(l10n.report),
    ),
    PopupMenuItem(
      enabled: chat.canWrite,
      value: () => blocked
          ? chat.setBlocked(pubkey, false)
          : blockAccount(
              context,
              chat: chat,
              pubkey: pubkey,
              onRemoved: onRemoved,
            ),
      child: Text(blocked ? l10n.unblock : l10n.block),
    ),
  ];
}

/// Report and block, for one account.
class AccountMenu extends StatelessWidget {
  final ChatService chat;
  final Profiles profiles;
  final String pubkey;

  const AccountMenu({
    super.key,
    required this.chat,
    required this.profiles,
    required this.pubkey,
  });

  @override
  Widget build(BuildContext context) => PopupMenuButton<VoidCallback>(
    tooltip: context.l10n.reportOrBlock,
    onSelected: (action) => action(),
    itemBuilder: (_) =>
        accountActions(context, chat: chat, profiles: profiles, pubkey: pubkey),
  );
}

/// The other accounts of a group, each with its [AccountMenu].
class MembersDialog extends StatelessWidget {
  final ChatService chat;
  final Profiles profiles;
  final Conversation conversation;

  const MembersDialog({
    super.key,
    required this.chat,
    required this.profiles,
    required this.conversation,
  });

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.members),
    contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
    content: SizedBox(
      width: 420,
      child: ListenableBuilder(
        listenable: chat,
        builder: (context, _) => ListView(
          shrinkWrap: true,
          children: [
            for (final pubkey in conversation.othersThan(chat.me))
              ListTile(
                leading: Avatar(profiles: profiles, pubkey: pubkey),
                title: ProfileName(profiles: profiles, pubkey: pubkey),
                subtitle: Text(
                  chat.isBlocked(pubkey)
                      ? context.l10n.blocked
                      : shortNpub(pubkey),
                ),
                trailing: AccountMenu(
                  chat: chat,
                  profiles: profiles,
                  pubkey: pubkey,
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

/// A box to tick in a dialog, in line with its text.
class _CheckRow extends StatelessWidget {
  final String label;
  final String? helper;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _CheckRow({
    required this.label,
    this.helper,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    void toggle() => onChanged(!value);
    // CheckboxListTile would indent the box by its splash
    return MergeSemantics(
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.standard,
        minLeadingWidth: Checkbox.width,
        horizontalTitleGap: 8,
        titleAlignment: helper == null ? null : ListTileTitleAlignment.top,
        leading: Padding(
          // the middle of the first line
          padding: EdgeInsets.only(top: helper == null ? 0 : 3),
          child: SizedBox.square(
            dimension: Checkbox.width,
            child: OverflowBox(
              maxWidth: double.infinity,
              maxHeight: double.infinity,
              child: ExcludeFocus(
                child: Checkbox(value: value, onChanged: (_) => toggle()),
              ),
            ),
          ),
        ),
        title: Text(label),
        subtitle: helper == null ? null : Text(helper!),
        onTap: toggle,
      ),
    );
  }
}

class _DeleteConversationRow extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;

  const _DeleteConversationRow({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) => _CheckRow(
    label: context.l10n.alsoDeleteConversation,
    helper: context.l10n.alsoDeleteConversationHelper,
    value: value,
    onChanged: onChanged,
  );
}

/// Gives true once [conversation] is deleted, and null or false when it stays.
class _BlockDialog extends StatefulWidget {
  final ChatService chat;
  final String pubkey;
  final Conversation conversation;

  const _BlockDialog({
    required this.chat,
    required this.pubkey,
    required this.conversation,
  });

  @override
  State<_BlockDialog> createState() => _BlockDialogState();
}

class _BlockDialogState extends State<_BlockDialog> {
  bool _delete = false;
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    final chat = widget.chat;
    final l10n = context.l10n;
    final delete = _delete;
    setState(() {
      _busy = true;
      _error = null;
    });
    if (delete) {
      try {
        await chat.removeConversation(widget.conversation);
      } on Exception catch (e) {
        if (!mounted) return;
        setState(() {
          _busy = false;
          _error = l10n.notDeleted('$e');
        });
        return;
      }
      if (!mounted) return;
    }
    if (chat.canWrite) chat.setBlocked(widget.pubkey, true);
    Navigator.of(context).pop(delete);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.blockTitle),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.blockBody),
              const SizedBox(height: 8),
              _DeleteConversationRow(
                value: _delete,
                onChanged: (value) => setState(() => _delete = value),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                ErrorText(_error!),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(l10n.block),
        ),
      ],
    );
  }
}

class _ReportDialog extends StatefulWidget {
  final ChatService chat;
  final Profiles profiles;
  final String pubkey;

  /// The conversation is deleted, whatever comes of the report.
  final VoidCallback onRemoved;

  const _ReportDialog({
    required this.chat,
    required this.profiles,
    required this.pubkey,
    required this.onRemoved,
  });

  @override
  State<_ReportDialog> createState() => _ReportDialogState();
}

class _ReportDialogState extends State<_ReportDialog> {
  final _details = TextEditingController();
  late final _canBlock =
      widget.chat.canWrite && !widget.chat.isBlocked(widget.pubkey);
  late bool _block = _canBlock;

  /// Null when there is none, or when the user cannot delete it.
  late Conversation? _conversation = widget.chat.canWrite
      ? widget.chat.heldWith(widget.pubkey)
      : null;
  bool _delete = false;
  ReportType? _type;
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  static String _labelOf(AppLocalizations l10n, ReportType type) =>
      switch (type) {
        ReportType.spam => l10n.reportSpam,
        ReportType.impersonation => l10n.reportImpersonation,
        ReportType.illegal => l10n.reportIllegal,
        ReportType.nudity => l10n.reportNudity,
        ReportType.profanity => l10n.reportProfanity,
        ReportType.malware => l10n.reportMalware,
        ReportType.other => l10n.reportOther,
      };

  Future<void> _submit() async {
    final chat = widget.chat;
    final l10n = context.l10n;
    setState(() {
      _sending = true;
      _error = null;
    });
    // first: a report cannot be taken back, so a refusal here must not leave
    // one to publish twice
    if (_conversation case final conversation? when _delete) {
      try {
        await chat.removeConversation(conversation);
      } on Exception catch (e) {
        if (!mounted) return;
        setState(() {
          _sending = false;
          _error = l10n.notDeleted('$e');
        });
        return;
      }
      if (!mounted) return;
      widget.onRemoved();
      setState(() => _conversation = null);
    }
    try {
      await chat.report(widget.pubkey, _type!, details: _details.text.trim());
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = l10n.notReported('$e');
      });
      return;
    }
    if (_block && chat.canWrite) chat.setBlocked(widget.pubkey, true);
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.report),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Avatar(
                    profiles: widget.profiles,
                    pubkey: widget.pubkey,
                    radius: 16,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ProfileName(
                      profiles: widget.profiles,
                      pubkey: widget.pubkey,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(l10n.reason, style: theme.textTheme.labelLarge),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                // a padded chip already keeps its neighbours apart vertically
                runSpacing:
                    theme.materialTapTargetSize == MaterialTapTargetSize.padded
                    ? 0
                    : 10,
                children: [
                  for (final type in ReportType.values)
                    ChoiceChip(
                      label: Text(_labelOf(l10n, type)),
                      selected: _type == type,
                      onSelected: (_) => setState(() => _type = type),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _details,
                minLines: 1,
                maxLines: 4,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  labelText: l10n.detailsOptional,
                  helperText: l10n.detailsArePublic,
                  helperMaxLines: 3,
                  enabledBorder: quietFieldBorder.copyWith(
                    borderSide: BorderSide(
                      color: theme.colorScheme.outlineVariant,
                    ),
                  ),
                ),
              ),
              if (_canBlock)
                _CheckRow(
                  label: l10n.alsoBlock,
                  value: _block,
                  onChanged: (value) => setState(() => _block = value),
                ),
              if (_conversation != null)
                _DeleteConversationRow(
                  value: _delete,
                  onChanged: (value) => setState(() => _delete = value),
                ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 5, left: 2),
                    child: KeyMark(KeyAxis.identity),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      l10n.reportIsPublic,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                ErrorText(_error!),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _type == null || _sending ? null : _submit,
          child: Text(l10n.report),
        ),
      ],
    );
  }
}

/// The accounts whose messages are hidden, and the way to show them again.
class BlockedScreen extends StatelessWidget {
  final ChatService chat;
  final Profiles profiles;

  const BlockedScreen({super.key, required this.chat, required this.profiles});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.l10n.blockedAccounts)),
    body: ListenableBuilder(
      listenable: chat,
      builder: (context, _) {
        final blocked = chat.blocked.toList();
        return CenteredScroll(
          maxWidth: 620,
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
          alignment: Alignment.topCenter,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const KeyMark(KeyAxis.data),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      blocked.isEmpty
                          ? context.l10n.nobodyBlocked
                          : context.l10n.blockedListBody,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              for (final pubkey in blocked)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Avatar(profiles: profiles, pubkey: pubkey),
                  title: ProfileName(profiles: profiles, pubkey: pubkey),
                  subtitle: Text(shortNpub(pubkey)),
                  trailing: TextButton(
                    onPressed: chat.canWrite
                        ? () => chat.setBlocked(pubkey, false)
                        : null,
                    child: Text(context.l10n.unblock),
                  ),
                ),
            ],
          ),
        );
      },
    ),
  );
}
