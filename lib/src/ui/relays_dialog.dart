import 'package:dostr_core/dostr_core.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'form_widgets.dart';
import 'l10n.dart';
import 'relay_note.dart';

/// Has the user add relays to [initial] and remove some, and closes once
/// [onSave] took the new list. What it throws is shown, and the dialog stays
/// open.
///
/// The relays of [recommended] that the list lacks are offered under it.
///
/// A relay the list gains is put to [check] at once, and shows its note on its
/// row. One whose note is not good is saved only once the user saw that.
///
/// With [replacing], the dialog opens without that relay, for the user to add
/// another.
Future<void> showRelaysDialog(
  BuildContext context, {
  required String title,
  required String helper,
  required List<String> initial,
  List<String> recommended = const [],
  RelayUrl? replacing,
  required Future<RelayNote?> Function(RelayUrl relay) check,
  required Future<void> Function(List<RelayUrl> relays) onSave,
}) => showDialog<void>(
  context: context,
  builder: (_) => _RelaysDialog(
    title: title,
    helper: helper,
    initial: initial,
    recommended: recommended,
    replacing: replacing,
    check: check,
    onSave: onSave,
  ),
);

class _RelaysDialog extends StatefulWidget {
  final String title;
  final String helper;
  final List<String> initial;
  final List<String> recommended;
  final RelayUrl? replacing;
  final Future<RelayNote?> Function(RelayUrl relay) check;
  final Future<void> Function(List<RelayUrl> relays) onSave;

  const _RelaysDialog({
    required this.title,
    required this.helper,
    required this.initial,
    required this.recommended,
    required this.replacing,
    required this.check,
    required this.onSave,
  });

  @override
  State<_RelaysDialog> createState() => _RelaysDialogState();
}

class _RelaysDialogState extends State<_RelaysDialog> {
  static final _separators = RegExp(r'[\s,]+');

  late final _initial = widget.initial
      .map(RelayUrl.tryParse)
      .nonNulls
      .toSet()
      .toList();
  late final _relays = [..._initial]..remove(widget.replacing);
  late final _recommended = widget.recommended
      .map(RelayUrl.tryParse)
      .nonNulls
      .toList();
  final _typed = TextEditingController();

  /// What was typed that is not a relay address. It stays in the field.
  var _notRelays = const <String>[];

  /// The relays being checked.
  final _checking = <RelayUrl, Future<void>>{};
  final _notes = <RelayUrl, RelayNote>{};
  var _busy = false;
  String? _failure;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  /// The relays the user may not want after all.
  Set<RelayUrl> get _doubtful => {
    for (final MapEntry(key: relay, value: note) in _notes.entries)
      if (note.level != RelayNoteLevel.good) relay,
  };

  Future<void> _check(RelayUrl relay) async {
    final note = await widget.check(relay);
    _checking.remove(relay);
    if (!mounted) return;
    setState(() {
      if (note != null && _relays.contains(relay)) _notes[relay] = note;
    });
  }

  void _add(RelayUrl relay) {
    if (_relays.contains(relay)) return;
    _relays.add(relay);
    if (!_initial.contains(relay)) _checking[relay] ??= _check(relay);
  }

  /// Moves the addresses in the field to the list, and says whether the field
  /// held nothing else.
  bool _addTyped() {
    final added = <RelayUrl>[];
    final notRelays = <String>[];
    for (final input in _typed.text.split(_separators)) {
      if (input.isEmpty) continue;
      final relay = RelayUrl.fromUserInput(input);
      relay == null ? notRelays.add(input) : added.add(relay);
    }
    final rest = notRelays.join(' ');
    setState(() {
      added.forEach(_add);
      _notRelays = notRelays;
      _typed.value = TextEditingValue(
        text: rest,
        selection: TextSelection.collapsed(offset: rest.length),
      );
    });
    return notRelays.isEmpty;
  }

  void _onTyped(String text) {
    // a pasted list, or Enter where it breaks the line
    if (text.contains('\n')) {
      _addTyped();
    } else {
      setState(() => _notRelays = const []);
    }
  }

  void _remove(RelayUrl relay) => setState(() {
    _relays.remove(relay);
    _notes.remove(relay);
  });

  Future<void> _save() async {
    final l10n = context.l10n;
    // what was typed and not added yet is meant to be saved too
    if (!_addTyped() || _relays.isEmpty) return;
    final seen = _doubtful;
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await Future.wait(_checking.values);
      if (!mounted) return;
      if (!seen.containsAll(_doubtful)) {
        setState(() => _busy = false);
        return;
      }
      await widget.onSave(_relays);
      if (mounted) Navigator.of(context).pop();
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failure = l10n.notSaved('$e');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final typed = _typed.text.trim().isNotEmpty;
    final changed = typed || !listEquals(_relays, _initial);
    final offered = _recommended.where((relay) => !_relays.contains(relay));
    return AlertDialog(
      title: Text(widget.title),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.helper),
            const SizedBox(height: 8),
            if (_relays.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  _initial.isEmpty ? l10n.giveOneRelay : l10n.keepOneRelay,
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            for (final relay in _relays)
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(relay),
                        if (_notes[relay] case final note?) RelayNoteText(note),
                      ],
                    ),
                  ),
                  if (_checking.containsKey(relay))
                    SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        semanticsLabel: l10n.working,
                      ),
                    ),
                  IconButton(
                    tooltip: l10n.removeRelay(relay),
                    icon: const Icon(Icons.close),
                    onPressed: _busy ? null : () => _remove(relay),
                  ),
                ],
              ),
            if (offered.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(l10n.recommendedRelays, style: theme.textTheme.labelLarge),
              for (final relay in offered)
                Row(
                  children: [
                    Expanded(child: Text(relay)),
                    IconButton(
                      tooltip: l10n.addThisRelay(relay),
                      icon: const Icon(Icons.add),
                      onPressed: _busy
                          ? null
                          : () => setState(() => _add(relay)),
                    ),
                  ],
                ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _typed,
              enabled: !_busy,
              autofocus: widget.replacing != null,
              // not one line, which would glue the lines of a pasted list
              minLines: 1,
              maxLines: 4,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: _onTyped,
              // in place of the default, which would leave the field
              onEditingComplete: _addTyped,
              decoration: InputDecoration(
                labelText: l10n.addRelay,
                hintText: 'wss://',
                errorMaxLines: 3,
                errorText: switch (_notRelays) {
                  [] => null,
                  [final input] => l10n.notARelayAddress(input),
                  _ => l10n.notRelayAddresses(
                    _notRelays.map((input) => '"$input"').join(', '),
                  ),
                },
                suffixIcon: IconButton(
                  tooltip: l10n.addRelay,
                  icon: const Icon(Icons.add),
                  onPressed: _busy ? null : _addTyped,
                ),
              ),
            ),
            if (_failure case final failure?) ...[
              const SizedBox(height: 12),
              ErrorText(failure),
            ],
            if (_busy) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(semanticsLabel: l10n.working),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _busy || !changed || (_relays.isEmpty && !typed)
              ? null
              : _save,
          child: Text(_doubtful.isEmpty ? l10n.saveRelays : l10n.saveAnyway),
        ),
      ],
    );
  }
}
