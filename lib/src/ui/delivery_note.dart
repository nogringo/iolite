import 'dart:async';

import 'package:dostr_core/dostr_core.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/deliveries.dart';
import '../chat/models.dart';
import '../profiles.dart';
import '../publish_refusals.dart';
import 'l10n.dart';
import 'profile_widgets.dart';
import 'relay_note.dart';
import 'relay_tile.dart';

/// Disabled until what it started ends.
class TryAgainButton extends StatefulWidget {
  final Future<void> Function() onPressed;

  const TryAgainButton({super.key, required this.onPressed});

  @override
  State<TryAgainButton> createState() => _TryAgainButtonState();
}

class _TryAgainButtonState extends State<TryAgainButton> {
  bool _busy = false;

  Future<void> _press() async {
    setState(() => _busy = true);
    try {
      await widget.onPressed();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: _busy ? null : _press,
    child: Text(context.l10n.tryAgain),
  );
}

/// Under a message the user sent, who it did not reach. The last one also says
/// that it is on its way, then that it was sent. The last note says whether it
/// is kept elsewhere than on this device.
class DeliveryNote extends StatelessWidget {
  final ChatMessage message;
  final bool isLast;

  /// Whether a screen reader says by itself what became of the last one.
  final bool announce;
  final ChatService chat;
  final Profiles profiles;
  final Future<void> Function() onTryAgain;

  /// Offers to let the relays that refused the message, by recipient, know who
  /// writes.
  final void Function(Map<String, Set<RelayUrl>> relays) onIdentify;

  const DeliveryNote({
    super.key,
    required this.message,
    required this.isLast,
    required this.announce,
    required this.chat,
    required this.profiles,
    required this.onTryAgain,
    required this.onIdentify,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final isNote = message.isNote;
    final states = chat.deliveriesOf(message.id);
    final recipients = message.participants.length - 1;
    final isOnlyHere =
        isNote &&
        isLast &&
        states.isNotEmpty &&
        !states.containsValue(DeliveryState.sending);

    Widget line(String text, Color color) => Text(
      text,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
    );

    Widget row(
      IconData icon,
      Color color,
      Widget text, {
      String? iconLabel,
      bool announce = true,
    }) => Semantics(
      liveRegion: announce,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color, semanticLabel: iconLabel),
          const SizedBox(width: 4),
          Flexible(child: text),
        ],
      ),
    );

    List<String> missedAs(DeliveryState state) => [
      for (final MapEntry(key: recipient, :value) in states.entries)
        if (value == state) recipient,
    ];

    Widget? problem(
      Iterable<String> missed, {
      required String? toAll,
      required String Function(String names) toSome,
      required IconData icon,
      required Color color,
    }) {
      if (missed.isEmpty) return null;
      return row(
        icon,
        color,
        toAll != null && missed.length == recipients
            ? line(toAll, color)
            : Names(
                profiles: profiles,
                pubkeys: missed,
                builder: (names) => line(toSome(names), color),
              ),
      );
    }

    Widget? progress() {
      final color = scheme.onSurfaceVariant;
      if (chat.hasArrived(message)) {
        return row(
          Icons.check,
          color,
          line(isNote ? l10n.noteSaved : l10n.messageSent, color),
          announce: announce,
        );
      }
      if (states.isEmpty) return null;
      if (isOnlyHere) {
        return row(
          Icons.cloud_off_outlined,
          color,
          line(l10n.noteOnlyHere, color),
          announce: announce,
        );
      }
      return row(
        Icons.schedule,
        color,
        // as high as the text that takes its place
        line('', color),
        iconLabel: isNote ? l10n.noteSaving : l10n.messageSending,
        announce: false,
      );
    }

    final failed = missedAs(DeliveryState.failed);
    final waiting = missedAs(DeliveryState.waiting);
    final answers = {
      if (!isNote)
        for (final recipient in failed.followedBy(waiting))
          recipient: ?chat.deliveries.answersOf(message.id, recipient),
    };
    bool isUnanswered(String recipient) =>
        answers[recipient]?.values.nonNulls.isEmpty ?? false;
    bool isUnexplained(String recipient) => !answers.containsKey(recipient);
    final problems = [
      if (!isNote) ...[
        ?problem(
          failed.where(
            (recipient) =>
                !isUnexplained(recipient) && !isUnanswered(recipient),
          ),
          toAll: recipients == 1 ? l10n.messageRefused : null,
          toSome: l10n.messageRefusedFor,
          icon: Icons.error_outline,
          color: scheme.error,
        ),
        ?problem(
          failed.where(isUnanswered),
          toAll: recipients == 1 ? l10n.messageNotSentUnanswered : null,
          toSome: l10n.messageNotSentUnansweredFor,
          icon: Icons.error_outline,
          color: scheme.error,
        ),
        ?problem(
          failed.where(isUnexplained),
          toAll: l10n.messageNotSent,
          toSome: l10n.messageNotSentTo,
          icon: Icons.error_outline,
          color: scheme.error,
        ),
        ?problem(
          waiting.where(isUnanswered),
          toAll: recipients == 1 ? l10n.messageWaitingUnanswered : null,
          toSome: l10n.messageWaitingUnansweredFor,
          icon: Icons.schedule,
          color: scheme.onSurfaceVariant,
        ),
        ?problem(
          waiting.where(isUnexplained),
          toAll: l10n.messageWaiting,
          toSome: l10n.messageWaitingFor,
          icon: Icons.schedule,
          color: scheme.onSurfaceVariant,
        ),
      ],
    ];
    final askingWho = chat.relaysAskingWho(message);
    final notes = [
      ...problems,
      if (problems.isEmpty && isLast) ?progress(),
      if (answers.isNotEmpty)
        TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => _AnswersDialog(
              title: failed.isEmpty ? l10n.messageWaiting : l10n.messageNotSent,
              answers: answers,
              isOpenTo: (relay, recipient) =>
                  chat.deliveries.isOpenTo(relay, message.id, recipient),
              profiles: profiles,
              isGroup: recipients > 1,
            ),
          ),
          child: Text(l10n.details),
        ),
      if (askingWho.isNotEmpty)
        TextButton(
          onPressed: () => onIdentify(askingWho),
          child: Text(l10n.identifyMyself),
        ),
      if (problems.isNotEmpty || (isOnlyHere && chat.dataRelays.isNotEmpty))
        TryAgainButton(onPressed: onTryAgain),
    ];
    if (notes.isEmpty) return const SizedBox();
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      children: notes,
    );
  }
}

/// Asks the user whether [relays] may know who writes. Pops true when they
/// agree.
class IdentifyDialog extends StatelessWidget {
  final Iterable<RelayUrl> relays;

  const IdentifyDialog({super.key, required this.relays});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.identifyMyselfTitle),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Text(
          l10n.identifyMyselfBody(
            [for (final relay in relays) shownRelay(relay)].join(', '),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.identifyMyself),
        ),
      ],
    );
  }
}

/// What the relays of each recipient answered to a message none of them took.
class _AnswersDialog extends StatelessWidget {
  final String title;
  final Map<String, Map<RelayUrl, String?>> answers;

  /// Whether a relay of a recipient knows who wrote the message.
  final bool Function(RelayUrl relay, String recipient) isOpenTo;
  final Profiles profiles;
  final bool isGroup;

  const _AnswersDialog({
    required this.title,
    required this.answers,
    required this.isOpenTo,
    required this.profiles,
    required this.isGroup,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(title),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            for (final MapEntry(key: recipient, value: answers)
                in answers.entries) ...[
              if (isGroup)
                Names(
                  profiles: profiles,
                  pubkeys: [recipient],
                  builder: (name) =>
                      Text(name, style: Theme.of(context).textTheme.titleSmall),
                ),
              for (final MapEntry(key: relay, value: answer) in answers.entries)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(shownRelay('$relay')),
                    RelayNoteText((
                      level: RelayNoteLevel.problem,
                      text: answer == null
                          ? l10n.relayNotAnswering
                          : noteWithDetail(
                              l10n,
                              l10n.relayRefusedMessage,
                              answer,
                            ),
                    )),
                    if (answer != null &&
                        mayDependOnSender(answer) &&
                        isOpenTo(relay, recipient))
                      Text(l10n.refusedKnowingSender),
                  ],
                ),
              if (answers.values.nonNulls.isEmpty) Text(l10n.unansweredHelp),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.close),
        ),
      ],
    );
  }
}
