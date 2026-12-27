import 'package:material_ui/material_ui.dart';

import '../profile_editor.dart';
import '../profiles.dart';
import '../services.dart';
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

  const NameBar(this.session, {super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final editor = session.profile;
      if (editor == null || session.nameDeclined) {
        return const SizedBox.shrink();
      }
      final l10n = context.l10n;
      return _WhileNameless(
        editor: editor,
        profiles: session.services.profiles,
        builder: (context, isSure) => !isSure
            ? const SizedBox.shrink()
            : ComposerBar(
                // a long label goes under the text
                text: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 16,
                  children: [
                    Text(l10n.namelessNotice),
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () => openProfile(context, editor),
                      child: Text(l10n.addYourName),
                    ),
                  ],
                ),
                action: IconButton(
                  tooltip: l10n.dismiss,
                  icon: const Icon(Icons.close, size: 20),
                  onPressed: session.declineName,
                ),
              ),
      );
    },
  );
}

/// Shows [builder] as long as the identity may have no name, which is sure once
/// its relays answered.
class _WhileNameless extends StatefulWidget {
  final ProfileEditor editor;
  final Profiles profiles;
  final Widget Function(BuildContext context, bool isSure) builder;

  const _WhileNameless({
    required this.editor,
    required this.profiles,
    required this.builder,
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
          ? const SizedBox.shrink()
          : widget.builder(context, nameless.hasData),
    ),
  );
}
