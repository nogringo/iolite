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
) async {
  final messenger = ScaffoldMessenger.of(context);
  final l10n = context.l10n;
  final reported = await showDialog<bool>(
    context: context,
    builder: (_) =>
        _ReportDialog(chat: chat, profiles: profiles, pubkey: pubkey),
  );
  if (reported ?? false) {
    messenger.showSnackBar(SnackBar(content: Text(l10n.accountReported)));
  }
}

/// Report and block for [pubkey], as the entries of a menu whose value is
/// called once picked.
List<PopupMenuEntry<VoidCallback>> accountActions(
  BuildContext context, {
  required ChatService chat,
  required Profiles profiles,
  required String pubkey,
}) {
  final blocked = chat.isBlocked(pubkey);
  final l10n = context.l10n;
  return [
    PopupMenuItem(
      value: () => _report(context, chat, profiles, pubkey),
      child: Text(l10n.report),
    ),
    PopupMenuItem(
      enabled: chat.canWrite,
      value: () => chat.setBlocked(pubkey, !blocked),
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

class _ReportDialog extends StatefulWidget {
  final ChatService chat;
  final Profiles profiles;
  final String pubkey;

  const _ReportDialog({
    required this.chat,
    required this.profiles,
    required this.pubkey,
  });

  @override
  State<_ReportDialog> createState() => _ReportDialogState();
}

class _ReportDialogState extends State<_ReportDialog> {
  final _details = TextEditingController();
  late final _canBlock =
      widget.chat.canWrite && !widget.chat.isBlocked(widget.pubkey);
  late bool _block = _canBlock;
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

  void _toggleBlock() => setState(() => _block = !_block);

  Future<void> _submit() async {
    final chat = widget.chat;
    final l10n = context.l10n;
    setState(() {
      _sending = true;
      _error = null;
    });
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
                // CheckboxListTile would indent the box by its splash
                MergeSemantics(
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    visualDensity: VisualDensity.standard,
                    minLeadingWidth: Checkbox.width,
                    horizontalTitleGap: 8,
                    leading: SizedBox.square(
                      dimension: Checkbox.width,
                      child: OverflowBox(
                        maxWidth: double.infinity,
                        maxHeight: double.infinity,
                        child: ExcludeFocus(
                          child: Checkbox(
                            value: _block,
                            onChanged: (_) => _toggleBlock(),
                          ),
                        ),
                      ),
                    ),
                    title: Text(l10n.alsoBlock),
                    onTap: _toggleBlock,
                  ),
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
