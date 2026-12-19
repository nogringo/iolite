import 'package:dostr_nip05/dostr_nip05.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/models.dart';
import '../chat/search.dart';
import '../config.dart';
import '../profiles.dart';
import '../services.dart';
import 'backup_dialog.dart';
import 'centered_scroll.dart';
import 'chat_view.dart';
import 'edit_profile_screen.dart';
import 'file_widgets.dart';
import 'identity_menu.dart';
import 'keys_screen.dart';
import 'l10n.dart';
import 'moderation.dart';
import 'npub_dialog.dart';
import 'profile_widgets.dart';
import 'secret_box.dart';
import 'theme.dart';

class HomeScreen extends StatefulWidget {
  final Session session;

  const HomeScreen({super.key, required this.session});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String? _openId;
  MessageTarget? _target;
  final _search = TextEditingController();
  String _query = '';

  ChatService get _chat => widget.session.chat!;
  Profiles get _profiles => widget.session.services.profiles;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _searchFor(String query) {
    if (_query.isEmpty && query.isNotEmpty) _loadNames();
    setState(() => _query = query);
  }

  void _clearSearch() {
    _search.clear();
    _searchFor('');
  }

  /// A search reads the names of every conversation, and the list only asked
  /// for those it showed.
  void _loadNames() {
    final unknown = {
      for (final conversation in _chat.conversations)
        for (final pubkey in conversation.othersThan(_chat.me))
          if (_profiles.known(pubkey) == null) pubkey,
    };
    for (final pubkey in unknown) {
      _profiles.of(pubkey).then((profile) {
        if (profile != null && mounted && _query.isNotEmpty) {
          setState(() {});
        }
      }).ignore();
    }
  }

  /// Opens [conversation] at the message [at], or at its latest.
  void _open(Conversation conversation, {required bool wide, ChatMessage? at}) {
    final target = at == null ? null : MessageTarget(at.id);
    if (wide) {
      setState(() {
        _openId = conversation.id;
        _target = target;
      });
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
              target: target,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _newChat({required bool wide}) async {
    final others = await showDialog<Set<String>>(
      context: context,
      builder: (_) => _NewChatDialog(nip05: widget.session.services.nip05),
    );
    if (others == null || others.isEmpty || !mounted) return;
    _open(_chat.conversationWith(others), wide: wide);
  }

  void _openProfile() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => EditProfileScreen(editor: widget.session.profile!),
    ),
  );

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
                            target: _target,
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
    final query = SearchQuery(_query);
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
              PopupMenuItem(value: _openProfile, child: Text(l10n.editProfile)),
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
            )
          else if (_chat.messageRelayRefusals.length case final refusing
              when refusing > 0)
            _Notice(
              axis: KeyAxis.identity,
              text: l10n.messageRelaysRefuseNotice(refusing),
              action: l10n.seeRelays,
              onAction: _openKeys,
            ),
          if (!_chat.canWrite)
            _Notice(
              axis: KeyAxis.data,
              text: l10n.readOnlyNotice,
              action: l10n.addKey,
              onAction: _openKeys,
            ),
          if (widget.session.relaysProblem != null)
            _Notice(
              axis: KeyAxis.data,
              text: l10n.dataRelaysUnreadNotice,
              action: l10n.tryAgain,
              onAction: widget.session.refreshDataRelays,
            )
          else if (_chat.dataRelayRefusals.length case final refusing
              when refusing > 0)
            _Notice(
              axis: KeyAxis.data,
              text: l10n.dataRelaysRefuseNotice(refusing),
              action: l10n.seeRelays,
              onAction: _openKeys,
            ),
          if (widget.session.backupDue && conversations.isNotEmpty)
            _Notice(
              axis: KeyAxis.identity,
              text: l10n.backupNotice,
              action: l10n.backUp,
              onAction: () => showBackupDialog(context, widget.session),
            ),
          if (conversations.isNotEmpty || _query.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: CallbackShortcuts(
                bindings: {
                  if (_query.isNotEmpty)
                    const SingleActivator(LogicalKeyboardKey.escape):
                        _clearSearch,
                },
                child: TextField(
                  controller: _search,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: l10n.search,
                    isDense: true,
                    enabledBorder: quietFieldBorder,
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: l10n.clearSearch,
                            icon: const Icon(Icons.close),
                            onPressed: _clearSearch,
                          ),
                  ),
                  onChanged: _searchFor,
                ),
              ),
            ),
          Expanded(
            child: !query.isEmpty
                ? _found(query, wide)
                : conversations.isEmpty
                ? _Empty(
                    me: _chat.me,
                    onNew: () => _newChat(wide: wide),
                  )
                : ListView.builder(
                    itemCount: conversations.length,
                    itemBuilder: (context, index) =>
                        _tile(conversations[index], wide),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _tile(Conversation conversation, bool wide) => _ConversationTile(
    chat: _chat,
    profiles: _profiles,
    conversation: conversation,
    selected: wide && conversation.id == _openId,
    onTap: () => _open(conversation, wide: wide),
  );

  Widget _found(SearchQuery query, bool wide) {
    final l10n = context.l10n;
    final SearchResults(:conversations, :messages) = search(
      _chat,
      query,
      nameOf: (pubkey) => _profiles.known(pubkey)?.name,
    );
    if (conversations.isEmpty && messages.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          l10n.nothingFound(_query.trim()),
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    // each kind under its title, when it found something
    final messagesFrom = conversations.isEmpty ? 0 : conversations.length + 1;
    return ListView.builder(
      itemCount: messagesFrom + (messages.isEmpty ? 0 : messages.length + 1),
      itemBuilder: (context, index) {
        if (index < messagesFrom) {
          return index == 0
              ? _SectionTitle(l10n.conversations)
              : _tile(conversations[index - 1], wide);
        }
        if (index == messagesFrom) return _SectionTitle(l10n.messages);
        final message = messages[index - messagesFrom - 1];
        return _FoundMessage(
          chat: _chat,
          profiles: _profiles,
          message: message,
          query: query,
          selected: wide && message.id == _target?.id,
          onTap: () => _open(
            _chat.conversationById(message.conversationId)!,
            wide: wide,
            at: message,
          ),
        );
      },
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String title;

  const _SectionTitle(this.title);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Semantics(
        header: true,
        child: Text(
          title,
          style: theme.textTheme.labelLarge?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

TextStyle? _timeStyle(ThemeData theme) => theme.textTheme.labelSmall?.copyWith(
  color: theme.colorScheme.onSurfaceVariant,
);

/// A message a search found, under the name of its conversation.
class _FoundMessage extends StatelessWidget {
  final ChatService chat;
  final Profiles profiles;
  final ChatMessage message;
  final SearchQuery query;
  final bool selected;
  final VoidCallback onTap;

  const _FoundMessage({
    required this.chat,
    required this.profiles,
    required this.message,
    required this.query,
    required this.selected,
    required this.onTap,
  });

  /// The text on one line, with the words found marked. It starts a little
  /// before the first of them when that one is too far in to show.
  List<InlineSpan> _excerpt(AppLocalizations l10n, TextStyle found) {
    final line = chat.textOf(message).replaceAll(RegExp(r'\s+'), ' ').trim();
    final first = query.rangesIn(line).firstOrNull?.$1 ?? 0;
    var from = 0;
    if (first > 24) {
      from = line.lastIndexOf(' ', first - 12) + 1;
      // a word too long to start from, as an address is
      if (first - from > 48) {
        from = first - 12;
        // not between the two halves of an emoji
        if (line.codeUnitAt(from) & 0xFC00 == 0xDC00) from--;
      }
    }
    final shown = line.substring(from);
    final spans = <InlineSpan>[
      if (message.sender == chat.me) TextSpan(text: l10n.ownMessagePreview('')),
      if (from > 0) const TextSpan(text: '...'),
    ];
    var at = 0;
    for (final (start, end) in query.rangesIn(shown)) {
      spans
        ..add(TextSpan(text: shown.substring(at, start)))
        ..add(TextSpan(text: shown.substring(start, end), style: found));
      at = end;
    }
    return spans..add(TextSpan(text: shown.substring(at)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final conversation = chat.conversationById(message.conversationId)!;
    final others = conversation.othersThan(chat.me).toList();
    return ListTile(
      selected: selected,
      onTap: onTap,
      leading: ConversationAvatar(
        profiles: profiles,
        conversationId: conversation.id,
        others: others,
      ),
      title: Row(
        children: [
          Expanded(
            child: ConversationTitle(
              profiles: profiles,
              others: others,
              subject: chat.subjectOf(conversation),
              style: const TextStyle(fontWeight: FontWeight.w500),
            ),
          ),
          const SizedBox(width: 8),
          Text(formatTime(message.createdAt), style: _timeStyle(theme)),
        ],
      ),
      subtitle: Text.rich(
        TextSpan(
          children: _excerpt(
            context.l10n,
            TextStyle(
              fontWeight: FontWeight.w700,
              color: theme.colorScheme.onSurface,
            ),
          ),
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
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
          ? groupActions(
              context,
              chat: chat,
              profiles: profiles,
              conversation: conversation,
            )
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
      onTap: onTap,
      leading: ConversationAvatar(
        profiles: profiles,
        conversationId: conversation.id,
        others: others,
      ),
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
          Text(formatTime(last.createdAt), style: _timeStyle(theme)),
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
                : Text(
                    preview,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                  ),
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

/// Nobody to read yet: how to be written to, and how to write first.
class _Empty extends StatefulWidget {
  final String me;
  final VoidCallback onNew;

  const _Empty({required this.me, required this.onNew});

  @override
  State<_Empty> createState() => _EmptyState();
}

class _EmptyState extends State<_Empty> {
  var _copied = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return CenteredScroll(
      maxWidth: 320,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              l10n.noConversations,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 8),
          Text(l10n.shareYourAddress, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          CopyButton(
            text: Npub(widget.me).encode(),
            label: l10n.copyYourAddress,
            copied: _copied,
            onCopied: () => setState(() => _copied = true),
            prominent: true,
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            icon: const Icon(Icons.qr_code, size: 18),
            label: Text(l10n.showQrCode),
            onPressed: () => showNpubDialog(context, widget.me),
          ),
          const SizedBox(height: 8),
          TextButton(onPressed: widget.onNew, child: Text(l10n.writeToSomeone)),
        ],
      ),
    );
  }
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
  final Nip05Resolver nip05;

  const _NewChatDialog({required this.nip05});

  @override
  State<_NewChatDialog> createState() => _NewChatDialogState();
}

class _NewChatDialogState extends State<_NewChatDialog> {
  final _controller = TextEditingController();
  String? _error;
  var _busy = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final l10n = context.l10n;
    final pubkeys = <String>{};
    final addresses = <String>{};
    for (final part in _controller.text.split(RegExp(r'[\s,]+'))) {
      if (part.isEmpty) continue;
      if (_pubkeyOf(part) case final pubkey?) {
        pubkeys.add(pubkey);
      } else if (Nip05.canonicalIdentifier(part) != null) {
        addresses.add(part);
      } else {
        setState(() => _error = l10n.notAPubkey(part));
        return;
      }
    }
    if (addresses.isNotEmpty) {
      setState(() {
        _busy = true;
        _error = null;
      });
      final (found, error) = await _lookUp(addresses, l10n);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error;
      });
      if (error != null) return;
      pubkeys.addAll(found);
    }
    // a dialog cancelled during the lookup is still mounted while it fades
    // out, and the pop would close the screen under it
    if (pubkeys.isEmpty || ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.of(context).pop(pubkeys);
  }

  /// The pubkeys [addresses] point to, and what to say about the first one
  /// that gave none.
  Future<(Set<String>, String?)> _lookUp(
    Set<String> addresses,
    AppLocalizations l10n,
  ) async {
    final results = await Future.wait([
      for (final address in addresses)
        // the key may have changed, and a retry must ask again
        widget.nip05
            .resolve(address, refresh: true)
            .then((result) => (address, result)),
    ]);
    final found = <String>{};
    for (final (address, result) in results) {
      switch (result) {
        case Nip05Found(:final data):
          found.add(data.pubkey);
        case Nip05NotFound():
          return (found, l10n.addressNotFound(address));
        case Nip05ResolveError():
          return (found, l10n.addressNotLookedUp(address));
      }
    }
    return (found, null);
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
        readOnly: _busy,
        minLines: 1,
        maxLines: 4,
        decoration: InputDecoration(
          labelText: context.l10n.nostrAddress,
          suffixIcon: _busy
              ? Padding(
                  padding: const EdgeInsets.all(16),
                  child: SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      semanticsLabel: context.l10n.working,
                    ),
                  ),
                )
              : null,
          helperText: context.l10n.severalKeysHelper,
          helperMaxLines: 3,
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
      FilledButton(
        onPressed: _busy ? null : _submit,
        child: Text(context.l10n.start),
      ),
    ],
  );
}
