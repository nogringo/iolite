import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/models.dart';
import '../profiles.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'moderation.dart';
import 'profile_widgets.dart';

String formatTime(int createdAt) {
  final time = DateTime.fromMillisecondsSinceEpoch(createdAt * 1000);
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  final sameDay =
      time.year == now.year && time.month == now.month && time.day == now.day;
  return sameDay
      ? '${two(time.hour)}:${two(time.minute)}'
      : '${two(time.day)}/${two(time.month)}';
}

class ConversationTitle extends StatelessWidget {
  final Profiles profiles;
  final List<String> others;
  final TextStyle? style;

  const ConversationTitle({
    super.key,
    required this.profiles,
    required this.others,
    this.style,
  });

  @override
  Widget build(BuildContext context) => Row(
    children: [
      for (final (index, pubkey) in others.take(3).indexed) ...[
        if (index > 0) Text(', ', style: style),
        Flexible(
          child: ProfileName(profiles: profiles, pubkey: pubkey, style: style),
        ),
      ],
      if (others.length > 3) Text(' +${others.length - 3}', style: style),
    ],
  );
}

class ChatView extends StatefulWidget {
  final ChatService chat;
  final Profiles profiles;
  final Conversation conversation;
  final bool showBack;

  const ChatView({
    super.key,
    required this.chat,
    required this.profiles,
    required this.conversation,
    this.showBack = false,
  });

  @override
  State<ChatView> createState() => _ChatViewState();
}

class _ChatViewState extends State<ChatView> {
  late final _input = TextEditingController(
    text: widget.chat.draft(widget.conversation.id),
  );
  final _focus = FocusNode();
  String? _newestAtOpen;
  String? _error;

  ChatService get _chat => widget.chat;
  Conversation get _conversation => widget.conversation;

  @override
  void initState() {
    super.initState();
    _newestAtOpen = _chat.messagesOf(_conversation).lastOrNull?.id;
    _chat.addListener(_onChat);
    _chat.markRead(_conversation);
  }

  @override
  void dispose() {
    _chat.removeListener(_onChat);
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChat() {
    if (!mounted) return;
    _chat.markRead(_conversation);
    // a draft written on another device, while nothing is typed here
    final draft = _chat.draft(_conversation.id);
    if (!_focus.hasFocus && _input.text != draft) _input.text = draft;
    setState(() {});
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    final l10n = context.l10n;
    _input.clear();
    _chat.setDraft(_conversation.id, '');
    setState(() => _error = null);
    try {
      await _chat.send(_conversation.othersThan(_chat.me), text);
    } on Exception catch (e) {
      if (!mounted) return;
      _input.text = text;
      setState(() => _error = l10n.notSent('$e'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final others = _conversation.othersThan(_chat.me).toList();
    final messages = _chat.messagesOf(_conversation);
    final isGroup = others.length > 1;
    final blocked = _chat.everyoneBlocked(_conversation);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 16, 8),
          child: Row(
            children: [
              if (widget.showBack)
                const BackButton()
              else
                const SizedBox(width: 8),
              Avatar(
                profiles: widget.profiles,
                pubkey: others.first,
                radius: 16,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Semantics(
                  header: true,
                  child: ConversationTitle(
                    profiles: widget.profiles,
                    others: others,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ),
              if (isGroup)
                IconButton(
                  tooltip: l10n.members,
                  icon: const Icon(Icons.group_outlined),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => MembersDialog(
                      chat: _chat,
                      profiles: widget.profiles,
                      conversation: _conversation,
                    ),
                  ),
                )
              else if (others.first != _chat.me)
                AccountMenu(
                  chat: _chat,
                  profiles: widget.profiles,
                  pubkey: others.first,
                ),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: messages.isEmpty
              ? Center(
                  child: Text(
                    l10n.noMessages,
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                  ),
                )
              : ListView.builder(
                  reverse: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  itemCount: messages.length,
                  itemBuilder: (context, index) {
                    final at = messages.length - 1 - index;
                    final message = messages[at];
                    final previous = at > 0 ? messages[at - 1] : null;
                    return _Bubble(
                      message: message,
                      mine: message.sender == _chat.me,
                      showSender:
                          isGroup &&
                          message.sender != _chat.me &&
                          previous?.sender != message.sender,
                      startsGroup: previous?.sender != message.sender,
                      // one that came in while the conversation is open
                      announce:
                          index == 0 &&
                          message.sender != _chat.me &&
                          message.id != _newestAtOpen,
                      profiles: widget.profiles,
                    );
                  },
                ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ErrorText(_error!),
          ),
        if (blocked)
          _BlockedBar(
            text: isGroup ? l10n.everyMemberBlocked : l10n.accountBlocked,
            onUnblock: isGroup || !_chat.canWrite
                ? null
                : () => _chat.setBlocked(others.first, false),
          )
        else
          _composer(),
      ],
    );
  }

  Widget _composer() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 8, 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: CallbackShortcuts(
            bindings: {const SingleActivator(LogicalKeyboardKey.enter): _send},
            child: TextField(
              controller: _input,
              focusNode: _focus,
              enabled: _chat.canWrite,
              minLines: 1,
              maxLines: 6,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                hintText: _chat.canWrite
                    ? context.l10n.messageHint
                    : context.l10n.addDataKeyToWrite,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
              ),
              onChanged: (text) => _chat.setDraft(_conversation.id, text),
            ),
          ),
        ),
        const SizedBox(width: 4),
        IconButton.filled(
          tooltip: context.l10n.send,
          icon: const Icon(Icons.arrow_upward),
          onPressed: _chat.canWrite ? _send : null,
        ),
      ],
    ),
  );
}

class _BlockedBar extends StatelessWidget {
  final String text;
  final VoidCallback? onUnblock;

  const _BlockedBar({required this.text, required this.onUnblock});

  @override
  Widget build(BuildContext context) => Container(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    padding: const EdgeInsets.fromLTRB(18, 12, 8, 12),
    child: Row(
      children: [
        Expanded(child: Text(text)),
        if (onUnblock != null)
          TextButton(onPressed: onUnblock, child: Text(context.l10n.unblock)),
      ],
    ),
  );
}

class _Bubble extends StatelessWidget {
  final ChatMessage message;
  final bool mine;
  final bool showSender;
  final bool startsGroup;
  final bool announce;
  final Profiles profiles;

  const _Bubble({
    required this.message,
    required this.mine,
    required this.showSender,
    required this.startsGroup,
    required this.announce,
    required this.profiles,
  });

  /// Alignment and color say who wrote a message: a screen reader needs it
  /// in words.
  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: profiles.of(message.sender),
    builder: (context, snapshot) {
      final who = mine
          ? context.l10n.you
          : snapshot.data?.name ?? shortNpub(message.sender);
      return Semantics(
        container: true,
        excludeSemantics: true,
        // once the name is known, or it would be read twice
        liveRegion:
            announce && snapshot.connectionState == ConnectionState.done,
        label: '$who, ${message.content}, ${formatTime(message.createdAt)}',
        child: _bubble(context),
      );
    },
  );

  Widget _bubble(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = mine ? scheme.onPrimary : scheme.onSurface;
    return Padding(
      padding: EdgeInsets.only(top: startsGroup ? 10 : 2),
      child: Column(
        crossAxisAlignment: mine
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          if (showSender)
            Padding(
              padding: const EdgeInsets.only(left: 12, bottom: 2),
              child: ProfileName(
                profiles: profiles,
                pubkey: message.sender,
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
              decoration: BoxDecoration(
                color: mine ? scheme.primary : scheme.surfaceContainer,
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(18),
                  topRight: const Radius.circular(18),
                  bottomLeft: Radius.circular(mine ? 18 : 4),
                  bottomRight: Radius.circular(mine ? 4 : 18),
                ),
              ),
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.end,
                spacing: 10,
                children: [
                  SelectableText(
                    message.content,
                    style: TextStyle(
                      color: foreground,
                      fontSize: 15,
                      height: 1.4,
                    ),
                  ),
                  Text(
                    formatTime(message.createdAt),
                    style: TextStyle(
                      color: foreground.withValues(alpha: 0.8),
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
