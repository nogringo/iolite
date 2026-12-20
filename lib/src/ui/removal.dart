import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/models.dart';
import 'form_widgets.dart';
import 'l10n.dart';

/// Has the user confirm that [message], which someone else wrote, leaves
/// their devices.
Future<bool> confirmRemoveMessage(
  BuildContext context,
  ChatService chat,
  ChatMessage message,
) => _confirm(
  context,
  title: context.l10n.deleteMessageTitle,
  body: context.l10n.removeMessageBody,
  remove: () => chat.removeMessages([message.id]),
);

/// The same for all there is in [conversation]. True once it is gone.
Future<bool> confirmRemoveConversation(
  BuildContext context,
  ChatService chat,
  Conversation conversation,
) => _confirm(
  context,
  title: context.l10n.deleteConversationTitle,
  body: conversation.othersThan(chat.me).first == chat.me
      ? context.l10n.deleteNotesBody
      : context.l10n.deleteConversationBody,
  remove: () => chat.removeConversation(conversation),
);

/// The same for all the [requests] at once, but for those the user accepted
/// since, on another device.
Future<bool> confirmRemoveRequests(
  BuildContext context,
  ChatService chat,
  List<Conversation> requests,
) => _confirm(
  context,
  title: context.l10n.deleteRequestsTitle(requests.length),
  body: context.l10n.deleteRequestsBody,
  remove: () =>
      chat.removeConversations(requests.where(chat.isRequest).toList()),
);

Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String body,
  required Future<void> Function() remove,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _RemoveDialog(title: title, body: body, remove: remove),
    ) ??
    false;

/// Stays open while the identity signs, and says when it did not.
class _RemoveDialog extends StatefulWidget {
  final String title, body;
  final Future<void> Function() remove;

  const _RemoveDialog({
    required this.title,
    required this.body,
    required this.remove,
  });

  @override
  State<_RemoveDialog> createState() => _RemoveDialogState();
}

class _RemoveDialogState extends State<_RemoveDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _remove() async {
    final l10n = context.l10n;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.remove();
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = l10n.notDeleted('$e');
      });
      return;
    }
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.body),
            if (_error != null) ...[
              const SizedBox(height: 12),
              ErrorText(_error!),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _busy ? null : _remove,
          child: Text(l10n.delete),
        ),
      ],
    );
  }
}
