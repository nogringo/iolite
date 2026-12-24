import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/models.dart';
import '../chat/search.dart';
import '../profiles.dart';
import 'file_widgets.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'profile_widgets.dart';
import 'theme.dart';

/// Forwards [message] to the conversation the user picks, and gives it once
/// the message went there. Null when the user gave up.
Future<Conversation?> showForwardDialog(
  BuildContext context, {
  required ChatService chat,
  required Profiles profiles,
  required ChatMessage message,
}) => showDialog<Conversation>(
  context: context,
  builder: (_) =>
      _ForwardDialog(chat: chat, profiles: profiles, message: message),
);

class _ForwardDialog extends StatefulWidget {
  final ChatService chat;
  final Profiles profiles;
  final ChatMessage message;

  const _ForwardDialog({
    required this.chat,
    required this.profiles,
    required this.message,
  });

  @override
  State<_ForwardDialog> createState() => _ForwardDialogState();
}

class _ForwardDialogState extends State<_ForwardDialog> {
  final _search = TextEditingController();

  /// The one it goes to, while it does.
  Conversation? _sending;
  String? _error;

  ChatService get _chat => widget.chat;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// Those of the user but the one it comes from, which [query] names.
  List<Conversation> _offered(SearchQuery query) => [
    for (final conversation in _chat.conversations)
      if (conversation.id != widget.message.conversationId &&
          !_chat.isRequest(conversation) &&
          !_chat.everyoneBlocked(conversation) &&
          (query.isEmpty ||
              query.matchesPeople([
                ?_chat.subjectOf(conversation),
                for (final pubkey in conversation.othersThan(_chat.me))
                  ?widget.profiles.known(pubkey)?.name,
              ], conversation.othersThan(_chat.me))))
        conversation,
  ];

  Future<void> _forward(Conversation to) async {
    final l10n = context.l10n;
    setState(() {
      _sending = to;
      _error = null;
    });
    try {
      await _chat.forward(widget.message, to.othersThan(_chat.me));
    } on ChatFileException catch (e) {
      return _failed(fileProblemText(l10n, e.problem, e.details));
    } on Exception catch (e) {
      return _failed(l10n.notSent('$e'));
    }
    if (mounted) Navigator.of(context).pop(to);
  }

  void _failed(String error) {
    if (!mounted) return;
    setState(() {
      _sending = null;
      _error = error;
    });
  }

  Widget _tile(Conversation conversation) {
    final others = conversation.othersThan(_chat.me).toList();
    final sending = _sending;
    return ListTile(
      key: ValueKey(conversation.id),
      enabled: sending == null && _chat.canReach(conversation),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      leading: ConversationAvatar(
        chat: _chat,
        profiles: widget.profiles,
        conversationId: conversation.id,
        others: others,
      ),
      title: ConversationTitle(
        profiles: widget.profiles,
        others: others,
        subject: _chat.subjectOf(conversation),
      ),
      trailing: identical(sending, conversation)
          ? SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                semanticsLabel: context.l10n.working,
              ),
            )
          : null,
      onTap: () => _forward(conversation),
    );
  }

  Widget _content() {
    final l10n = context.l10n;
    final query = SearchQuery(_search.text);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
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
              _forward(offered.single);
            }
          },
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
    final l10n = context.l10n;
    final offered = _offered(query);
    return offered.isEmpty
        ? Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              query.isEmpty
                  ? l10n.nowhereToForward
                  : l10n.nothingFound(_search.text.trim()),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          )
        // its own Material, or the tiles would paint past the list
        : Material(
            type: MaterialType.transparency,
            child: ListView(
              padding: EdgeInsets.zero,
              children: [for (final one in offered) _tile(one)],
            ),
          );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // on a phone the keyboard would leave no room to a list in a window
    if (MediaQuery.sizeOf(context).shortestSide < 600) {
      return Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(
            leading: const CloseButton(),
            title: Text(l10n.forwardTo),
          ),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: _content(),
            ),
          ),
        ),
      );
    }
    return SafeArea(
      child: AlertDialog(
        title: Text(l10n.forwardTo),
        content: SizedBox(width: 420, height: 380, child: _content()),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.cancel),
          ),
        ],
      ),
    );
  }
}
