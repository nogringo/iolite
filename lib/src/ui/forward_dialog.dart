import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/models.dart';
import '../profiles.dart';
import 'conversation_dialog.dart';
import 'file_widgets.dart';
import 'l10n.dart';

/// Forwards [message] to the conversation the user picks, and gives it once
/// the message went there. Null when the user gave up.
Future<Conversation?> showForwardDialog(
  BuildContext context, {
  required ChatService chat,
  required Profiles profiles,
  required ChatMessage message,
}) {
  final l10n = context.l10n;
  return showDialog<Conversation>(
    context: context,
    builder: (_) => ConversationDialog(
      chat: chat,
      profiles: profiles,
      title: l10n.forwardTo,
      exceptId: message.conversationId,
      nowhere: l10n.nowhereToForward,
      onPick: (to) async {
        try {
          await chat.forward(message, to.othersThan(chat.me));
          return null;
        } on ChatFileException catch (e) {
          return fileProblemText(l10n, e.problem, e.details);
        } on Exception catch (e) {
          return l10n.notSent('$e');
        }
      },
    ),
  );
}
