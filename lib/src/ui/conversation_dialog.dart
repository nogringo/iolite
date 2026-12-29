import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/models.dart';
import '../chat/search.dart';
import '../profiles.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'pending_requests.dart';
import 'profile_widgets.dart';
import 'theme.dart';
import 'window_header.dart';

/// Has the user pick one of their conversations, and closes with it.
class ConversationDialog extends StatefulWidget {
  final ChatService chat;
  final Profiles profiles;
  final String title;

  /// The conversation that is not offered.
  final String? exceptId;

  /// Said when there is none to offer.
  final String? nowhere;

  /// Runs before the dialog closes with the one picked. It stays open when this
  /// answers why it did not work.
  final Future<String?> Function(Conversation to)? onPick;

  /// Has the user say who a new conversation is with. Null to offer none.
  final Future<Set<String>?> Function()? onNew;

  const ConversationDialog({
    super.key,
    required this.chat,
    required this.profiles,
    required this.title,
    this.exceptId,
    this.nowhere,
    this.onPick,
    this.onNew,
  });

  @override
  State<ConversationDialog> createState() => _ConversationDialogState();
}

class _ConversationDialogState extends State<ConversationDialog> {
  final _search = TextEditingController();

  /// The one picked, while [ConversationDialog.onPick] runs.
  Conversation? _picked;
  String? _error;

  ChatService get _chat => widget.chat;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// Those of the user that [query] names.
  List<Conversation> _offered(SearchQuery query) => [
    for (final conversation in _chat.conversations)
      if (conversation.id != widget.exceptId &&
          !_chat.isRequest(conversation) &&
          !_chat.everyoneBlocked(conversation) &&
          (query.isEmpty ||
              query.matchesPeople([
                ?_chat.subjectOf(conversation),
                if (conversation.othersThan(_chat.me).contains(_chat.me))
                  context.l10n.notesToYourself,
                for (final pubkey in conversation.othersThan(_chat.me))
                  ...?widget.profiles.known(pubkey)?.names,
              ], conversation.othersThan(_chat.me))))
        conversation,
  ];

  Future<void> _pick(Conversation to) async {
    if (widget.onPick case final onPick?) {
      setState(() {
        _picked = to;
        _error = null;
      });
      final error = await onPick(to);
      if (!mounted) return;
      if (error != null) {
        return setState(() {
          _picked = null;
          _error = error;
        });
      }
    }
    Navigator.of(context).pop(to);
  }

  Future<void> _new(Future<Set<String>?> Function() onNew) async {
    final others = await onNew();
    if (others != null && mounted) await _pick(_chat.conversationWith(others));
  }

  Widget _newTile(Future<Set<String>?> Function() onNew) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      enabled: _picked == null,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      leading: CircleAvatar(
        backgroundColor: scheme.surfaceContainerHigh,
        foregroundColor: scheme.onSurfaceVariant,
        child: const Icon(Icons.edit_outlined),
      ),
      title: Text(context.l10n.newConversation),
      onTap: () => _new(onNew),
    );
  }

  Widget _tile(Conversation conversation) {
    final others = conversation.othersThan(_chat.me).toList();
    final picked = _picked;
    return ListTile(
      key: ValueKey(conversation.id),
      enabled: picked == null && _chat.canReach(conversation),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      leading: ConversationAvatar(
        chat: _chat,
        profiles: widget.profiles,
        conversationId: conversation.id,
        others: others,
      ),
      title: ConversationTitle(
        chat: _chat,
        profiles: widget.profiles,
        others: others,
        subject: _chat.subjectOf(conversation),
      ),
      trailing: identical(picked, conversation)
          ? SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                semanticsLabel: context.l10n.working,
              ),
            )
          : null,
      onTap: () => _pick(conversation),
    );
  }

  Widget _content() {
    final l10n = context.l10n;
    final query = SearchQuery(_search.text);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NamedByHint(
          controller: _search,
          hint: l10n.search,
          child: TextField(
            controller: _search,
            autofocus: true,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: l10n.search,
              isDense: true,
              enabledBorder: quietFieldBorder,
              prefixIcon: const Icon(Icons.search),
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) {
              final offered = _offered(query);
              if (offered.length == 1 && _chat.canReach(offered.single)) {
                _pick(offered.single);
              }
            },
          ),
        ),
        if (_error case final error?) ...[
          const SizedBox(height: 8),
          ErrorText(error),
        ],
        const SizedBox(height: 8),
        Expanded(
          child: ListenableBuilder(
            listenable: _chat,
            builder: (context, _) => _list(query),
          ),
        ),
      ],
    );
  }

  Widget _list(SearchQuery query) {
    final offered = _offered(query);
    final nothing = query.isEmpty
        ? widget.nowhere
        : context.l10n.nothingFound(_search.text.trim());
    // its own Material, or the tiles would paint past the list
    return Material(
      type: MaterialType.transparency,
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          if (widget.onNew case final onNew?) _newTile(onNew),
          for (final one in offered) _tile(one),
          if (offered.isEmpty && nothing != null)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  nothing,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // on a phone the keyboard would leave no room to a list in a window
    if (MediaQuery.sizeOf(context).shortestSide < 600) {
      return Dialog.fullscreen(
        child: Scaffold(
          appBar: WindowHeader(
            child: AppBar(
              leading: const CloseButton(),
              title: Text(widget.title),
            ),
          ),
          body: SafeArea(
            child: BelowRequests(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: _content(),
              ),
            ),
          ),
        ),
      );
    }
    return SafeArea(
      child: AlertDialog(
        title: Text(widget.title),
        content: SizedBox(width: 420, height: 380, child: _content()),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.l10n.cancel),
          ),
        ],
      ),
    );
  }
}
