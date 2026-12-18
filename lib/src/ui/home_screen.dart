import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/models.dart';
import '../config.dart';
import '../profiles.dart';
import '../services.dart';
import 'chat_view.dart';
import 'file_widgets.dart';
import 'identity_menu.dart';
import 'keys_screen.dart';
import 'l10n.dart';
import 'moderation.dart';
import 'profile_widgets.dart';
import 'theme.dart';

class HomeScreen extends StatefulWidget {
  final Session session;

  const HomeScreen({super.key, required this.session});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String? _openId;

  ChatService get _chat => widget.session.chat!;
  Profiles get _profiles => widget.session.services.profiles;

  void _open(Conversation conversation, {required bool wide}) {
    if (wide) {
      setState(() => _openId = conversation.id);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          body: SafeArea(
            child: ChatView(
              chat: _chat,
              profiles: _profiles,
              conversation: conversation,
              showBack: true,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _newChat({required bool wide}) async {
    final others = await showDialog<Set<String>>(
      context: context,
      builder: (_) => const _NewChatDialog(),
    );
    if (others == null || others.isEmpty || !mounted) return;
    _open(_chat.conversationWith(others), wide: wide);
  }

  void _openKeys() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => KeysScreen(session: widget.session),
    ),
  );

  void _openBlocked() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => BlockedScreen(chat: _chat, profiles: _profiles),
    ),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 840;
      return ListenableBuilder(
        listenable: _chat,
        builder: (context, _) {
          final list = _list(wide);
          if (!wide) return list;
          final open = _chat.conversationById(_openId);
          return Scaffold(
            body: SafeArea(
              child: Row(
                children: [
                  SizedBox(width: 340, child: list),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: open == null
                        ? const _NothingOpen()
                        : ChatView(
                            key: ValueKey(open.id),
                            chat: _chat,
                            profiles: _profiles,
                            conversation: open,
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );

  Widget _list(bool wide) {
    final conversations = _chat.conversations;
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.messages),
        actions: [
          IconButton(
            tooltip: l10n.newConversation,
            icon: const Icon(Icons.edit_outlined),
            onPressed: () => _newChat(wide: wide),
          ),
          IdentityMenu(
            session: widget.session,
            actions: [
              PopupMenuItem(value: _openKeys, child: Text(l10n.keysAndRelays)),
              PopupMenuItem(
                value: _openBlocked,
                child: Text(l10n.blockedAccounts),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          if (!_chat.hasDmRelays)
            _Notice(
              axis: KeyAxis.identity,
              text: l10n.noDmRelaysNotice,
              action: l10n.publishRelays(fallbackRelays.length),
              onAction: () => _chat.publishDmRelays(fallbackRelays),
            ),
          if (!_chat.canWrite)
            _Notice(
              axis: KeyAxis.data,
              text: l10n.readOnlyNotice,
              action: l10n.addKey,
              onAction: _openKeys,
            ),
          Expanded(
            child: conversations.isEmpty
                ? _Empty(onNew: () => _newChat(wide: wide))
                : ListView.builder(
                    itemCount: conversations.length,
                    itemBuilder: (context, index) {
                      final conversation = conversations[index];
                      return _ConversationTile(
                        chat: _chat,
                        profiles: _profiles,
                        conversation: conversation,
                        selected: wide && conversation.id == _openId,
                        onTap: () => _open(conversation, wide: wide),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _ConversationTile extends StatelessWidget {
  final ChatService chat;
  final Profiles profiles;
  final Conversation conversation;
  final bool selected;
  final VoidCallback onTap;

  const _ConversationTile({
    required this.chat,
    required this.profiles,
    required this.conversation,
    required this.selected,
    required this.onTap,
  });

  /// Report and block without opening the conversation, which would mark
  /// it read.
  Future<void> _menu(BuildContext context, Offset at) async {
    final others = conversation.othersThan(chat.me);
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(
        at & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: others.length > 1
          ? [
              PopupMenuItem(
                enabled: chat.canWrite,
                value: () => showDialog<void>(
                  context: context,
                  builder: (_) =>
                      GroupNameDialog(chat: chat, conversation: conversation),
                ),
                child: Text(context.l10n.nameGroup),
              ),
              PopupMenuItem(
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
            ]
          : accountActions(
              context,
              chat: chat,
              profiles: profiles,
              pubkey: others.first,
            ),
    );
    if (context.mounted) action?.call();
  }

  @override
  Widget build(BuildContext context) {
    // nobody to report in the notes to oneself
    if (conversation.othersThan(chat.me).first == chat.me) {
      return _tile(context);
    }
    void menuAtCenter() {
      final box = context.findRenderObject()! as RenderBox;
      _menu(context, box.localToGlobal(box.size.center(Offset.zero)));
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.contextMenu): menuAtCenter,
        const SingleActivator(LogicalKeyboardKey.f10, shift: true):
            menuAtCenter,
      },
      child: Semantics(
        onLongPress: menuAtCenter,
        onLongPressHint: context.l10n.showActions,
        child: GestureDetector(
          excludeFromSemantics: true,
          onLongPressStart: (details) => _menu(context, details.globalPosition),
          onSecondaryTapUp: (details) => _menu(context, details.globalPosition),
          child: _tile(context),
        ),
      ),
    );
  }

  Widget _tile(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final others = conversation.othersThan(chat.me).toList();
    final last = chat.lastOf(conversation)!;
    final unread = chat.unreadOf(conversation);
    final draft = chat.draft(conversation.id);
    final String preview;
    if (chat.isGroup(conversation) && last.onlyNames) {
      preview = last.subject!.isEmpty
          ? l10n.groupNameRemoved
          : l10n.groupNamed(last.subject!);
    } else {
      final file = last.file;
      final content = file == null ? chat.textOf(last) : fileLabel(l10n, file);
      preview = last.sender == chat.me
          ? l10n.ownMessagePreview(content)
          : content;
    }
    return ListTile(
      selected: selected,
      selectedTileColor: theme.colorScheme.surfaceContainer,
      onTap: onTap,
      leading: Avatar(profiles: profiles, pubkey: others.first),
      // the time and the count sit in the two lines, which grow with the
      // text size where a trailing column would overflow
      title: Row(
        children: [
          Expanded(
            child: ConversationTitle(
              profiles: profiles,
              others: others,
              subject: chat.subjectOf(conversation),
              style: TextStyle(
                fontWeight: unread > 0 ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(formatTime(last.createdAt), style: theme.textTheme.labelSmall),
        ],
      ),
      subtitle: Row(
        children: [
          Expanded(
            child: draft.isNotEmpty
                ? Text(
                    l10n.draftPreview(draft),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: theme.colorScheme.tertiary),
                  )
                : Text(preview, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          if (unread > 0) ...[
            const SizedBox(width: 8),
            Badge(
              label: Text('$unread', semanticsLabel: l10n.unreadCount(unread)),
              backgroundColor: theme.colorScheme.primary,
            ),
          ],
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  final KeyAxis axis;
  final String text;
  final String action;
  final VoidCallback onAction;

  const _Notice({
    required this.axis,
    required this.text,
    required this.action,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) => Container(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    padding: const EdgeInsets.fromLTRB(18, 12, 8, 12),
    child: Row(
      children: [
        KeyMark(axis),
        const SizedBox(width: 14),
        Expanded(child: Text(text)),
        TextButton(onPressed: onAction, child: Text(action)),
      ],
    ),
  );
}

class _Empty extends StatelessWidget {
  final VoidCallback onNew;

  const _Empty({required this.onNew});

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(context.l10n.noConversations),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: onNew,
            child: Text(context.l10n.writeToSomeone),
          ),
        ],
      ),
    ),
  );
}

class _NothingOpen extends StatelessWidget {
  const _NothingOpen();

  @override
  Widget build(BuildContext context) => Center(
    child: Text(
      context.l10n.pickConversation,
      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
    ),
  );
}

class _NewChatDialog extends StatefulWidget {
  const _NewChatDialog();

  @override
  State<_NewChatDialog> createState() => _NewChatDialogState();
}

class _NewChatDialogState extends State<_NewChatDialog> {
  final _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final pubkeys = <String>{};
    for (final part in _controller.text.split(RegExp(r'[\s,]+'))) {
      if (part.isEmpty) continue;
      final pubkey = _pubkeyOf(part);
      if (pubkey == null) {
        setState(() => _error = context.l10n.notAPubkey(part));
        return;
      }
      pubkeys.add(pubkey);
    }
    if (pubkeys.isEmpty) return;
    Navigator.of(context).pop(pubkeys);
  }

  static final _hex = RegExp(r'^[0-9a-f]{64}$');

  static String? _pubkeyOf(String input) {
    if (_hex.hasMatch(input)) return input;
    try {
      return switch (Nip19Entity.decode(input)) {
        Npub(:final pubkey) || Nprofile(:final pubkey) => pubkey,
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.newConversation),
    content: SizedBox(
      width: 420,
      child: TextField(
        controller: _controller,
        autofocus: true,
        minLines: 1,
        maxLines: 4,
        decoration: InputDecoration(
          labelText: 'npub',
          helperText: context.l10n.severalKeysHelper,
          errorText: _error,
          errorMaxLines: 3,
        ),
        onSubmitted: (_) => _submit(),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(onPressed: _submit, child: Text(context.l10n.start)),
    ],
  );
}
