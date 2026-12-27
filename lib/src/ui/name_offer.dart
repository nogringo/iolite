import 'package:material_ui/material_ui.dart';

import '../profile_editor.dart';
import '../profiles.dart';
import '../services.dart';
import 'backup_dialog.dart';
import 'chat_view.dart' show ComposerBar;
import 'edit_profile_screen.dart';
import 'l10n.dart';

/// Offers a name to an identity that has none: whoever it writes to would see
/// an npub. Says nothing when the profile could not be read.
class NameOffer extends StatelessWidget {
  final ProfileEditor editor;
  final Profiles profiles;

  const NameOffer({super.key, required this.editor, required this.profiles});

  @override
  Widget build(BuildContext context) => _WhileNameless(
    editor: editor,
    profiles: profiles,
    // its place is kept, so that nothing moves once the relays answered
    builder: (context, isSure) => Visibility(
      visible: isSure,
      maintainState: true,
      maintainAnimation: true,
      maintainSize: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Center(
          child: TextButton.icon(
            icon: const Icon(Icons.person_outline, size: 18),
            label: Text(context.l10n.addYourName),
            onPressed: () => openProfile(context, editor),
          ),
        ),
      ),
    ),
  );
}

/// The same in a conversation, where someone who was invited lands without
/// going through the home screen, until the user says no.
class NameBar extends StatelessWidget {
  final Session session;

  /// What takes its place once the name is settled.
  final Widget next;

  const NameBar(this.session, {super.key, this.next = const SizedBox.shrink()});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final editor = session.profile;
      if (editor == null || session.nameDeclined) return next;
      final l10n = context.l10n;
      return _WhileNameless(
        editor: editor,
        profiles: session.services.profiles,
        otherwise: next,
        builder: (context, isSure) => !isSure
            ? const SizedBox.shrink()
            : _OfferBar(
                text: l10n.namelessNotice,
                action: l10n.addYourName,
                onAction: () => openProfile(context, editor),
                onDismiss: session.declineName,
              ),
      );
    },
  );
}

/// Says in a conversation that the browser may erase the account, to someone
/// an invitation brought there. It comes back with the next conversation.
class ErasureBar extends StatefulWidget {
  final Session session;

  const ErasureBar(this.session, {super.key});

  @override
  State<ErasureBar> createState() => _ErasureBarState();
}

class _ErasureBarState extends State<ErasureBar> {
  var _isDismissed = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, _) => _isDismissed || !mayBeErased(widget.session)
        ? const SizedBox.shrink()
        : _OfferBar(
            text: context.l10n.backupNoticeErasable,
            action: context.l10n.backUp,
            onAction: () => showBackupDialog(context, widget.session),
            onDismiss: () => setState(() => _isDismissed = true),
          ),
  );
}

class _OfferBar extends StatelessWidget {
  final String text;
  final String action;
  final VoidCallback onAction;
  final VoidCallback onDismiss;

  const _OfferBar({
    required this.text,
    required this.action,
    required this.onAction,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) => ComposerBar(
    // a long label goes under the text
    text: Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 16,
      children: [
        Text(text),
        TextButton(
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
          ),
          onPressed: onAction,
          child: Text(action),
        ),
      ],
    ),
    action: IconButton(
      tooltip: context.l10n.dismiss,
      icon: const Icon(Icons.close, size: 20),
      onPressed: onDismiss,
    ),
  );
}

/// Shows [builder] as long as the identity may have no name, which is sure once
/// its relays answered.
class _WhileNameless extends StatefulWidget {
  final ProfileEditor editor;
  final Profiles profiles;
  final Widget Function(BuildContext context, bool isSure) builder;

  /// What shows instead once it has a name, or when nobody knows.
  final Widget otherwise;

  const _WhileNameless({
    required this.editor,
    required this.profiles,
    required this.builder,
    this.otherwise = const SizedBox.shrink(),
  });

  @override
  State<_WhileNameless> createState() => _WhileNamelessState();
}

class _WhileNamelessState extends State<_WhileNameless> {
  late final Future<bool> _nameless = _isNameless();

  bool get _hasKnownName =>
      widget.profiles.known(widget.editor.me)?.name != null;

  Future<bool> _isNameless() async {
    if (_hasKnownName) return false;
    try {
      final profile = await widget.editor.read();
      return profile == null ||
          Profile.fromContent(profile.content).name == null;
    } on ProfileNotReadException {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.profiles,
    builder: (context, _) => FutureBuilder(
      future: _nameless,
      builder: (context, nameless) => nameless.data == false || _hasKnownName
          ? widget.otherwise
          : widget.builder(context, nameless.hasData),
    ),
  );
}
