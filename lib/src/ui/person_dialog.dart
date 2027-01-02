import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/services.dart' show LengthLimitingTextInputFormatter;
import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../profiles.dart';
import 'copy_button.dart';
import 'l10n.dart';

/// Has the user give [pubkey] a name and a note, which nobody else sees.
class PersonDialog extends StatefulWidget {
  final ChatService chat;
  final Profiles profiles;
  final String pubkey;

  const PersonDialog({
    super.key,
    required this.chat,
    required this.profiles,
    required this.pubkey,
  });

  @override
  State<PersonDialog> createState() => _PersonDialogState();
}

class _PersonDialogState extends State<PersonDialog> {
  late final _nameBefore = widget.chat.nameGivenTo(widget.pubkey) ?? '';
  late final _noteBefore = widget.chat.noteOn(widget.pubkey);
  late final _name = TextEditingController(text: _nameBefore);
  late final _note = TextEditingController(text: _noteBefore);

  @override
  void dispose() {
    _name.dispose();
    _note.dispose();
    super.dispose();
  }

  void _save() {
    // another device may have changed what was left as it is
    widget.chat.describe(
      widget.pubkey,
      name: _name.text == _nameBefore ? null : _name.text,
      note: _note.text == _noteBefore ? null : _note.text,
    );
    Navigator.of(context).pop();
  }

  /// Their public name, so that nobody passes for someone else under the one
  /// the user gave.
  Widget _nameField() => FutureBuilder(
    future: widget.profiles.of(widget.pubkey),
    builder: (context, _) {
      final l10n = context.l10n;
      final publicName = widget.profiles.known(widget.pubkey)?.publicName;
      return TextField(
        controller: _name,
        // the keyboard of a phone would cover the note there is to read
        autofocus: _nameBefore.isEmpty && _noteBefore.isEmpty,
        textCapitalization: TextCapitalization.words,
        textInputAction: TextInputAction.next,
        inputFormatters: [LengthLimitingTextInputFormatter(80)],
        decoration: InputDecoration(
          labelText: l10n.name,
          helperText: publicName == null ? null : l10n.publicName(publicName),
          helperMaxLines: 2,
        ),
      );
    },
  );

  Widget _npub() {
    final theme = Theme.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            shortNpub(widget.pubkey),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        CopyIconButton(
          text: Npub(widget.pubkey).encode(),
          tooltip: context.l10n.copyNpub,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.nameAndNote),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.nameAndNoteBody),
            const SizedBox(height: 16),
            _nameField(),
            const SizedBox(height: 16),
            TextField(
              controller: _note,
              textCapitalization: TextCapitalization.sentences,
              minLines: 3,
              maxLines: 8,
              inputFormatters: [LengthLimitingTextInputFormatter(2000)],
              decoration: InputDecoration(
                labelText: l10n.note,
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 8),
            _npub(),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        ListenableBuilder(
          listenable: widget.chat,
          builder: (context, _) => FilledButton(
            onPressed: widget.chat.canWrite ? _save : null,
            child: Text(l10n.save),
          ),
        ),
      ],
    );
  }
}
