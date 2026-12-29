import 'package:dostr_core/dostr_core.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'address_field.dart';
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
/// A relay the list loses stays on its row, struck through, until the save. With
/// [replacing], the dialog opens with that relay already removed, for the user
/// to add another.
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
  late final _initial = widget.initial
      .map(RelayUrl.tryParse)
      .nonNulls
      .toSet()
      .toList();

  /// Those of [_initial] the list loses.
  late final _removed = {?widget.replacing};
  final _added = <RelayUrl>[];
  late final _offered = _parsed(widget.offered);
  late final _folded = _parsed(widget.folded);
  final _typed = AddressController(RelayUrl.fromUserInput);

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

  /// The list to save.
  List<RelayUrl> get _relays => [
    for (final relay in _initial)
      if (!_removed.contains(relay)) relay,
    ..._added,
  ];

  static Map<String, List<RelayUrl>> _parsed(
    Map<String, List<String>> groups,
  ) => groups.map(
    (title, relays) =>
        MapEntry(title, relays.map(RelayUrl.tryParse).nonNulls.toList()),
  );

  /// Those of [groups] that have no row yet.
  Map<String, List<RelayUrl>> _leftOf(Map<String, List<RelayUrl>> groups) => {
    for (final MapEntry(key: title, value: relays) in groups.entries)
      if (relays.where((relay) => !_hasRow(relay)).toList() case final left
          when left.isNotEmpty)
        title: left,
  };

  bool _hasRow(RelayUrl relay) =>
      _initial.contains(relay) || _added.contains(relay);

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
      if (note != null && _added.contains(relay)) _notes[relay] = note;
    });
  }

  void _add(RelayUrl relay) {
    _removed.remove(relay);
    if (_hasRow(relay)) return;
    _added.add(relay);
    _checking[relay] ??= _check(relay);
  }

  /// Moves the addresses in the field to the list, and says whether the field
  /// held nothing else.
  bool _addTyped() {
    setState(() => _typed.take().forEach(_add));
    return _typed.refused.isEmpty;
  }

  void _remove(RelayUrl relay) => setState(() {
    if (!_added.remove(relay)) _removed.add(relay);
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

  Widget _row(RelayUrl relay) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final isLeaving = _removed.contains(relay);
    return RelayTile(
      key: _rows[relay] ??= GlobalKey(),
      services: widget.services,
      relay: relay,
      detailed: !isLeaving,
      isLeaving: isLeaving,
      actions: [
        if (_checking.containsKey(relay))
          SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              semanticsLabel: l10n.working,
            ),
          ),
        if (isLeaving)
          IconButton(
            tooltip: l10n.keepRelay(shownRelay(relay)),
            icon: const Icon(Icons.undo),
            onPressed: _busy
                ? null
                : () => setState(() => _removed.remove(relay)),
          )
        else
          IconButton(
            tooltip: l10n.removeRelay(shownRelay(relay)),
            icon: const Icon(Icons.close),
            onPressed: _busy ? null : () => _remove(relay),
          ),
      ],
      children: [
        if (isLeaving)
          Semantics(
            liveRegion: true,
            child: Text(l10n.relayLeaves, style: theme.textTheme.bodySmall),
          )
        else if (_notes[relay] case final note?)
          RelayNoteText(note),
      ],
    );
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
    final typed = !_typed.isBlank;
    final changed = typed || !listEquals(_relays, _initial);
    final offered = _leftOf(_offered);
    final folded = _leftOf(_folded);
    return ListDialog(
      title: widget.title,
      folded: [
        for (final MapEntry(key: title, value: relays) in folded.entries)
          FoldedChoices(
            title: title,
            child: _OnceAnswered(
              services: widget.services,
              relays: relays,
              child: Column(
                children: [for (final relay in relays) _offer(relay)],
              ),
            ),
          ),
      ],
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
        for (final relay in [..._initial, ..._added]) _row(relay),
        const SizedBox(height: 12),
        AddressField(
          controller: _typed,
          enabled: !_busy,
          // the keyboard would hide the relays offered
          autofocus:
              widget.replacing != null && offered.isEmpty && folded.isEmpty,
          label: l10n.addRelay,
          hint: 'wss://',
          refusedOne: l10n.notARelayAddress,
          refusedMany: l10n.notRelayAddresses,
          onAdd: _addTyped,
          onChanged: () => setState(() {}),
        ),
        if (_failure case final failure?) ...[
          const SizedBox(height: 12),
          ErrorText(failure),
        ],
        if (_busy) ...[
          const SizedBox(height: 12),
          LinearProgressIndicator(semanticsLabel: l10n.working),
        ],
        for (final MapEntry(key: title, value: relays) in offered.entries) ...[
          const SizedBox(height: 12),
          Text(title, style: theme.textTheme.labelLarge),
          for (final relay in relays) _offer(relay),
        ],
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
