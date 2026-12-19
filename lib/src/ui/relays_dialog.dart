import 'package:dostr_core/dostr_core.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'form_widgets.dart';
import 'l10n.dart';

/// Has the user add relays to [initial] and remove some, and closes once
/// [onSave] took the new list. What it throws is shown, and the dialog stays
/// open.
///
/// The relays of [recommended] that the list lacks are offered under it.
///
/// A relay the list gains is put to [answers] at once: one that does not
/// answer says so on its row, and is saved only once the user saw that.
Future<void> showRelaysDialog(
  BuildContext context, {
  required String title,
  required String helper,
  required List<String> initial,
  List<String> recommended = const [],
  required Future<bool> Function(RelayUrl relay) answers,
  required Future<void> Function(List<RelayUrl> relays) onSave,
}) => showDialog<void>(
  context: context,
  builder: (_) => _RelaysDialog(
    title: title,
    helper: helper,
    initial: initial,
    recommended: recommended,
    answers: answers,
    onSave: onSave,
  ),
);

class _RelaysDialog extends StatefulWidget {
  final String title;
  final String helper;
  final List<String> initial;
  final List<String> recommended;
  final Future<bool> Function(RelayUrl relay) answers;
  final Future<void> Function(List<RelayUrl> relays) onSave;

  const _RelaysDialog({
    required this.title,
    required this.helper,
    required this.initial,
    required this.recommended,
    required this.answers,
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
  late final _relays = [..._initial];
  late final _recommended = widget.recommended
      .map(RelayUrl.tryParse)
      .nonNulls
      .toList();
  final _typed = TextEditingController();

  /// What was typed that is not a relay address. It stays in the field.
  var _notRelays = const <String>[];

  /// The relays being asked whether they answer.
  final _asked = <RelayUrl, Future<void>>{};
  final _silent = <RelayUrl>{};
  var _busy = false;
  String? _failure;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  Future<void> _ask(RelayUrl relay) async {
    final answers = await widget.answers(relay);
    _asked.remove(relay);
    if (!mounted) return;
    setState(() {
      if (!answers && _relays.contains(relay)) _silent.add(relay);
    });
  }

  void _add(RelayUrl relay) {
    if (_relays.contains(relay)) return;
    _relays.add(relay);
    if (!_initial.contains(relay)) _asked[relay] ??= _ask(relay);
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
    _silent.remove(relay);
  });

  Future<void> _save() async {
    final l10n = context.l10n;
    // what was typed and not added yet is meant to be saved too
    if (!_addTyped() || _relays.isEmpty) return;
    final seen = {..._silent};
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await Future.wait(_asked.values);
      if (!mounted) return;
      if (_silent.any((relay) => !seen.contains(relay))) {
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
                        if (_silent.contains(relay))
                          DefaultTextStyle.merge(
                            style: theme.textTheme.bodySmall,
                            child: ErrorText(l10n.relayNotAnswering),
                          ),
                      ],
                    ),
                  ),
                  if (_asked.containsKey(relay))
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
          child: Text(_silent.isEmpty ? l10n.saveRelays : l10n.saveAnyway),
        ),
      ],
    );
  }
}
