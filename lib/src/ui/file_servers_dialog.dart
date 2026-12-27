import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'address_field.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'relay_tile.dart';

/// Has the user add file servers to [initial] and remove some, and closes once
/// [onSave] took the new list, which may be empty: [whenEmpty] says what
/// happens then. What it throws is shown, and the dialog stays open.
///
/// The servers of [offered] that the list lacks are shown under it. Those of
/// [folded] too, each list under its title, once the user asks for them.
///
/// [relays] may present the servers that share their address.
Future<void> showFileServersDialog(
  BuildContext context, {
  required Services services,
  required List<String> relays,
  required String title,
  required String helper,
  required String whenEmpty,
  required List<BlossomServerUrl> initial,
  required List<String> offered,
  Map<String, List<String>> folded = const {},
  required Future<void> Function(List<BlossomServerUrl> servers) onSave,
}) => showDialog<void>(
  context: context,
  builder: (_) => _FileServersDialog(
    services: services,
    relays: relays,
    title: title,
    helper: helper,
    whenEmpty: whenEmpty,
    initial: initial,
    offered: offered,
    folded: folded,
    onSave: onSave,
  ),
);

class _FileServersDialog extends StatefulWidget {
  final Services services;
  final List<String> relays;
  final String title;
  final String helper;
  final String whenEmpty;
  final List<BlossomServerUrl> initial;
  final List<String> offered;
  final Map<String, List<String>> folded;
  final Future<void> Function(List<BlossomServerUrl> servers) onSave;

  const _FileServersDialog({
    required this.services,
    required this.relays,
    required this.title,
    required this.helper,
    required this.whenEmpty,
    required this.initial,
    required this.offered,
    required this.folded,
    required this.onSave,
  });

  @override
  State<_FileServersDialog> createState() => _FileServersDialogState();
}

class _FileServersDialogState extends State<_FileServersDialog> {
  late final _servers = [...widget.initial];
  final _typed = AddressController(BlossomServerUrl.fromUserInput);
  var _busy = false;
  String? _failure;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  bool get _changed => !listEquals(_servers, widget.initial);

  void _add(BlossomServerUrl server) {
    if (!_servers.contains(server)) _servers.add(server);
  }

  /// Moves the addresses in the field to the list, and says whether the field
  /// held nothing else.
  bool _addTyped() {
    setState(() => _typed.take().forEach(_add));
    return _typed.refused.isEmpty;
  }

  Future<void> _save() async {
    final l10n = context.l10n;
    // what was typed and not added yet is meant to be saved too
    if (!_addTyped()) return;
    if (!_changed) return Navigator.of(context).pop();
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await widget.onSave(_servers);
      if (mounted) Navigator.of(context).pop();
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failure = l10n.notSaved('$e');
      });
    }
  }

  /// Those of [servers] that the list lacks.
  List<BlossomServerUrl> _leftOf(List<String> servers) => [
    for (final server in servers.map(BlossomServerUrl.tryParse).nonNulls)
      if (!_servers.contains(server)) server,
  ];

  Widget _offer(BlossomServerUrl server) => _row(
    server,
    tooltip: context.l10n.addThisRelay(shownServer(server)),
    icon: Icons.add,
    onPressed: () => setState(() => _add(server)),
  );

  Widget _row(
    BlossomServerUrl server, {
    required String tooltip,
    required IconData icon,
    required VoidCallback onPressed,
  }) => FileServerTile(
    services: widget.services,
    relays: widget.relays,
    server: server,
    actions: [
      IconButton(
        tooltip: tooltip,
        icon: Icon(icon),
        onPressed: _busy ? null : onPressed,
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final offered = _leftOf(widget.offered);
    final folded = {
      for (final MapEntry(key: title, value: servers) in widget.folded.entries)
        title: _leftOf(servers),
    };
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
            if (_servers.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  widget.whenEmpty,
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            for (final server in _servers)
              _row(
                server,
                tooltip: l10n.removeRelay(shownServer(server)),
                icon: Icons.close,
                onPressed: () => setState(() => _servers.remove(server)),
              ),
            const SizedBox(height: 12),
            AddressField(
              controller: _typed,
              enabled: !_busy,
              label: l10n.addServer,
              hint: 'https://',
              refusedOne: l10n.notAServerAddress,
              refusedMany: l10n.notServerAddresses,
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
            if (offered.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(l10n.recommendedRelays, style: theme.textTheme.labelLarge),
              for (final server in offered) _offer(server),
            ],
            for (final MapEntry(key: title, value: servers) in folded.entries)
              if (servers.isNotEmpty)
                FoldedChoices(
                  title: title,
                  child: Column(
                    children: [for (final server in servers) _offer(server)],
                  ),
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
          onPressed: _busy || !_changed && _typed.isBlank ? null : _save,
          child: Text(l10n.saveServers),
        ),
      ],
    );
  }
}
