import 'package:dostr_core/dostr_core.dart';
import 'package:material_ui/material_ui.dart';

import '../message_relay_checks.dart';
import 'l10n.dart';

enum RelayNoteLevel { good, warning, problem }

/// What the user should know about a relay of a list.
typedef RelayNote = ({RelayNoteLevel level, String text});

/// Null when [relay] answers.
Future<RelayNote?> noteIfSilent(
  RelayManager relayManager,
  RelayUrl relay,
  AppLocalizations l10n,
) async => (await relayManager.connectRelay(relay)).connected
    ? null
    : (level: RelayNoteLevel.problem, text: l10n.relayNotAnswering);

/// The machine-readable prefixes of NIP-01 and NIP-42.
final _prefix = RegExp(
  r'^(duplicate|pow|blocked|rate-limited|invalid|restricted|mute|error|'
  r'auth-required)(:|$)',
);

/// [note], then what a relay said in [detail] past its prefix, if anything.
String noteWithDetail(AppLocalizations l10n, String note, String detail) {
  final said = detail.trim().replaceFirst(_prefix, '').trim();
  return said.isEmpty ? note : l10n.relayNoteDetail(note, said);
}

RelayNote messageRelayNote(AppLocalizations l10n, MessageRelayCheck check) {
  final detail = check.detail;
  return switch (check.verdict) {
    MessageRelayVerdict.protects when check.refusesCalls => (
      level: RelayNoteLevel.warning,
      text: l10n.relayProtectsWithoutCalls,
    ),
    MessageRelayVerdict.protects => (
      level: RelayNoteLevel.good,
      text: l10n.relayProtectsMessages,
    ),
    MessageRelayVerdict.exposes => (
      level: RelayNoteLevel.warning,
      text: l10n.relayExposesMessages,
    ),
    MessageRelayVerdict.unknown => (
      level: RelayNoteLevel.warning,
      text: l10n.relayNotChecked,
    ),
    MessageRelayVerdict.membersOnly => (
      level: RelayNoteLevel.problem,
      text: noteWithDetail(l10n, l10n.relayMembersOnly, detail),
    ),
    MessageRelayVerdict.withholds => (
      level: RelayNoteLevel.problem,
      text: l10n.relayWithholdsMessages,
    ),
    MessageRelayVerdict.refusesAnonymous => (
      level: RelayNoteLevel.problem,
      text: l10n.relayRefusesAnonymous,
    ),
    MessageRelayVerdict.refuses => (
      level: RelayNoteLevel.problem,
      text: noteWithDetail(l10n, l10n.relayRefusesMessages, detail),
    ),
    MessageRelayVerdict.silent => (
      level: RelayNoteLevel.problem,
      text: l10n.relayNotAnswering,
    ),
  };
}

/// A note under its relay, read out by a screen reader when it appears.
class RelayNoteText extends StatelessWidget {
  final RelayNote note;

  const RelayNoteText(this.note, {super.key});

  /// Where the text of a note starts, past its icon.
  static const textIndent = 18.0;
  static const _iconSize = 14.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (icon, color) = switch (note.level) {
      RelayNoteLevel.good => (Icons.check, scheme.onSurfaceVariant),
      RelayNoteLevel.warning => (Icons.info_outline, scheme.onSurface),
      RelayNoteLevel.problem => (Icons.error_outline, scheme.error),
    };
    return Semantics(
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(
              top: 1,
              end: textIndent - _iconSize,
            ),
            child: Icon(icon, size: _iconSize, color: color),
          ),
          Expanded(
            child: Text(
              note.text,
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}
