import 'package:dostr_core/dostr_core.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'relay_note.dart';
import 'relay_tile.dart';

/// Has the user add relays to [initial] and remove some, and closes once
/// [onSave] took the new list. What it throws is shown, and the dialog stays
/// open.
///
/// The relays of [offered] that the list lacks are shown under it, each group
/// under its title. Those of [folded] too, once the user asks for them: before
/// that, none of these relays hears from this device.
///
/// A relay the list gains is put to [check] at once, and shows its note on its
/// row. One whose note is not good is saved only once the user saw that.
///
/// With [replacing], the dialog opens without that relay, for the user to add
/// another.
Future<void> showRelaysDialog(
  BuildContext context, {
  required Services services,
  required String title,
  required String helper,
  required List<String> initial,
  Map<String, List<String>> offered = const {},
  Map<String, List<String>> folded = const {},
  RelayUrl? replacing,
  required Future<RelayNote?> Function(RelayUrl relay) check,
  required Future<void> Function(List<RelayUrl> relays) onSave,
}) => showDialog<void>(
  context: context,
  builder: (_) => _RelaysDialog(
    services: services,
    title: title,
    helper: helper,
    initial: initial,
    offered: offered,
    folded: folded,
    replacing: replacing,
    check: check,
    onSave: onSave,
  ),
);

/// Those of [relays] that are not among [others]: a relay that has both the
/// messages of the identity and the data of its data keys sees that they go
/// together.
List<String> apartFrom(List<RelayUrl> others, List<String> relays) => [
  for (final relay in relays)
    if (!others.contains(relay)) relay,
];

class _RelaysDialog extends StatefulWidget {
  final Services services;
  final String title;
  final String helper;
  final List<String> initial;
  final Map<String, List<String>> offered;
  final Map<String, List<String>> folded;
  final RelayUrl? replacing;
  final Future<RelayNote?> Function(RelayUrl relay) check;
  final Future<void> Function(List<RelayUrl> relays) onSave;

  const _RelaysDialog({
    required this.services,
    required this.title,
    required this.helper,
    required this.initial,
    required this.offered,
    required this.folded,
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
  late final _offered = _parsed(widget.offered);
  late final _folded = _parsed(widget.folded);
  final _typed = TextEditingController();

  /// What was typed that is not a relay address. It stays in the field.
  var _notRelays = const <String>[];

  /// The relays being checked.
  final _checking = <RelayUrl, Future<void>>{};
  final _notes = <RelayUrl, RelayNote>{};
  final _rows = <RelayUrl, GlobalKey>{};
  var _busy = false;
  String? _failure;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  static Map<String, List<RelayUrl>> _parsed(
    Map<String, List<String>> groups,
  ) => groups.map(
    (title, relays) =>
        MapEntry(title, relays.map(RelayUrl.tryParse).nonNulls.toList()),
  );

  /// What the list still lacks of [groups].
  Map<String, List<RelayUrl>> _leftOf(Map<String, List<RelayUrl>> groups) => {
    for (final MapEntry(key: title, value: relays) in groups.entries)
      if (relays.where((relay) => !_relays.contains(relay)).toList()
          case final left when left.isNotEmpty)
        title: left,
  };

  /// Scrolls up to [relay], whose note the user should see.
  void _reveal(RelayUrl relay) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final row = _rows[relay]?.currentContext;
        if (row == null) return;
        Scrollable.ensureVisible(
          row,
          duration: const Duration(milliseconds: 200),
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        );
      });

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
      final unseen = _doubtful.difference(seen);
      if (unseen.isNotEmpty) {
        setState(() => _busy = false);
        _reveal(unseen.first);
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

  Widget _offer(RelayUrl relay) => RelayTile(
    services: widget.services,
    relay: relay,
    actions: [
      IconButton(
        tooltip: context.l10n.addThisRelay(shownRelay(relay)),
        icon: const Icon(Icons.add),
        onPressed: _busy
            ? null
            : () {
                setState(() => _add(relay));
                _reveal(relay);
              },
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final typed = _typed.text.trim().isNotEmpty;
    final changed = typed || !listEquals(_relays, _initial);
    final offered = _leftOf(_offered);
    final folded = _leftOf(_folded);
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
              RelayTile(
                key: _rows[relay] ??= GlobalKey(),
                services: widget.services,
                relay: relay,
                actions: [
                  if (_checking.containsKey(relay))
                    SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        semanticsLabel: l10n.working,
                      ),
                    ),
                  IconButton(
                    tooltip: l10n.removeRelay(shownRelay(relay)),
                    icon: const Icon(Icons.close),
                    onPressed: _busy ? null : () => _remove(relay),
                  ),
                ],
                children: [
                  if (_notes[relay] case final note?) RelayNoteText(note),
                ],
              ),
            const SizedBox(height: 12),
            TextField(
              controller: _typed,
              enabled: !_busy,
              // the keyboard would hide the relays offered
              autofocus:
                  widget.replacing != null && offered.isEmpty && folded.isEmpty,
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
            for (final MapEntry(key: title, value: relays)
                in offered.entries) ...[
              const SizedBox(height: 12),
              Text(title, style: theme.textTheme.labelLarge),
              for (final relay in relays) _offer(relay),
            ],
            for (final MapEntry(key: title, value: relays) in folded.entries)
              ExpansionTile(
                key: PageStorageKey(title),
                title: Text(title, style: theme.textTheme.labelLarge),
                tilePadding: const EdgeInsetsDirectional.only(end: 8),
                shape: const Border(),
                collapsedShape: const Border(),
                children: [
                  _OnceAnswered(
                    services: widget.services,
                    relays: relays,
                    child: Column(
                      children: [for (final relay in relays) _offer(relay)],
                    ),
                  ),
                ],
              ),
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

/// Shows [child] once [relays] said what they are, or had the time to: its
/// rows would otherwise move under the finger as the answers come.
class _OnceAnswered extends StatefulWidget {
  final Services services;
  final List<RelayUrl> relays;
  final Widget child;

  const _OnceAnswered({
    required this.services,
    required this.relays,
    required this.child,
  });

  @override
  State<_OnceAnswered> createState() => _OnceAnsweredState();
}

class _OnceAnsweredState extends State<_OnceAnswered> {
  static const _patience = Duration(seconds: 2);

  late final Future<void> _answers = Future.wait([
    for (final relay in widget.relays)
      widget.services.relayInfo
          .getRelayInfo(relay)
          .then<void>((_) {}, onError: (_) {}),
  ]).timeout(_patience, onTimeout: () => const []);

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _answers,
    builder: (context, snapshot) =>
        snapshot.connectionState == ConnectionState.done
        ? widget.child
        : LinearProgressIndicator(semanticsLabel: context.l10n.loading),
  );
}
