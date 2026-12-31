import 'package:dostr_core/dostr_core.dart';
import 'package:material_ui/material_ui.dart';

import '../config.dart';
import '../services.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'relay_note.dart';
import 'relay_tile.dart';
import 'relays_dialog.dart';

/// Has the user change where the data keys of [session] keep their data.
Future<void> showDataRelaysDialog(
  BuildContext context,
  Session session, {
  String? helper,
  List<RelayUrl>? initial,
  RelayUrl? replacing,
}) {
  final l10n = context.l10n;
  final messageRelays = session.chat?.identityRelays ?? const <RelayUrl>[];
  return showRelaysDialog(
    context,
    services: session.services,
    title: l10n.dataRelays,
    helper: helper ?? l10n.dataRelaysHelper,
    initial: initial ?? session.chat?.dataRelays ?? const [],
    offered: {
      l10n.recommendedRelays: apartFrom(messageRelays, recommendedDataRelays),
    },
    folded: {l10n.otherDataRelays: apartFrom(messageRelays, otherDataRelays)},
    replacing: replacing,
    check: (relay) => noteIfSilent(session.services.relayManager, relay, l10n),
    onSave: session.setDataRelays,
  );
}

/// Asks whether the data keys of [session] may show the addresses of
/// [Session.relaysToConfirm], or offers to pick other relays.
Future<void> showConfirmDataRelaysDialog(
  BuildContext context,
  Session session,
) async {
  final wantsOthers = await showDialog<bool>(
    context: context,
    builder: (_) => _ConfirmDialog(session),
  );
  if (wantsOthers == true && context.mounted) {
    await showDataRelaysDialog(context, session);
  }
}

class _ConfirmDialog extends StatefulWidget {
  final Session session;

  const _ConfirmDialog(this.session);

  @override
  State<_ConfirmDialog> createState() => _ConfirmDialogState();
}

class _ConfirmDialogState extends State<_ConfirmDialog> {
  late final _relays = widget.session.relaysToConfirm;
  var _busy = false;
  String? _failure;

  Future<void> _publish() async {
    final l10n = context.l10n;
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await widget.session.confirmDataRelays();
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
    return AlertDialog(
      title: Text(l10n.publishRelaysTitle),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.publishRelaysBody),
            const SizedBox(height: 12),
            for (final relay in _relays)
              RelayTile(services: widget.session.services, relay: relay),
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
          child: Text(l10n.later),
        ),
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(true),
          child: Text(l10n.chooseOtherRelays),
        ),
        FilledButton(
          onPressed: _busy ? null : _publish,
          child: Text(l10n.publishRelays),
        ),
      ],
    );
  }
}
