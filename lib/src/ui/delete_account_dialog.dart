import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../profiles.dart';
import '../services.dart';
import '../vanish.dart';
import 'backup_dialog.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'playable_media.dart';
import 'profile_widgets.dart';

/// Deletes the account of [session] from this device, and from Nostr too when
/// the user wants to.
Future<void> showDeleteAccountDialog(BuildContext context, Session session) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DeleteAccountDialog(session: session),
    );

enum _Step {
  choosing,

  /// The identity is asked for a signature, and nothing is deleted yet.
  signing,
  deleting,
  deleted,
}

class _DeleteAccountDialog extends StatefulWidget {
  final Session session;

  const _DeleteAccountDialog({required this.session});

  @override
  State<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<_DeleteAccountDialog> {
  var _step = _Step.choosing;
  var _fromNostr = false;
  var _understood = false;
  String? _error;

  /// What became of the request to the relays, null when none was sent.
  VanishResult? _result;

  Session get _session => widget.session;

  Future<void> _delete() async {
    final l10n = context.l10n;
    void fail(String error) {
      if (!mounted) return;
      setState(() {
        _step = _Step.choosing;
        _error = error;
      });
    }

    setState(() {
      _step = _fromNostr ? _Step.signing : _Step.deleting;
      _error = null;
    });
    if (_fromNostr) {
      final List<VanishRequest> requests;
      try {
        requests = await _session.signVanishRequests();
      } on Exception catch (e) {
        return fail(l10n.notDeleted('$e'));
      }
      if (!mounted) return;
      setState(() => _step = _Step.deleting);
      _result = await _session.vanish(requests);
      if (_result == null) return fail(l10n.noRelayDeleted);
    }
    Object? failure;
    try {
      await _session.services.eraseAccount();
      await deleteMediaLeftovers();
    } catch (e) {
      failure = e;
    }
    if (!mounted) return;
    if (failure == null && !_fromNostr) return _leave();
    setState(() {
      _step = _Step.deleted;
      _error = failure == null ? null : l10n.notAllDeleted('$failure');
    });
  }

  /// Closes the screens under this dialog too: their account is gone.
  void _leave() => Navigator.of(context).popUntil((route) => route.isFirst);

  void _pick(bool? fromNostr) => setState(() {
    _fromNostr = fromNostr!;
    _understood = false;
    _error = null;
  });

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _step == _Step.choosing || _step == _Step.signing,
    onPopInvokedWithResult: (popped, _) {
      if (!popped && _step == _Step.deleted) _leave();
    },
    child: _step == _Step.deleted ? _outcome(context) : _choice(context),
  );

  Widget _outcome(BuildContext context) {
    final l10n = context.l10n;
    final result = _result;
    return AlertDialog(
      title: Text(_error == null ? l10n.accountDeleted : l10n.deleteAccount),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (result != null) ...[
              Text(
                result.erased == result.asked
                    ? l10n.publishedErased
                    : l10n.publishedMayRemain,
              ),
              Details(
                [
                  l10n.relaysErasedAll(result.erased, result.asked),
                  if (result.partial > 0)
                    l10n.relaysDeletedKnown(result.partial),
                  if (result.silent > 0) l10n.silentRelaysAskedAgain,
                ].join(' '),
              ),
            ],
            if (_error != null) ...[
              if (result != null) const SizedBox(height: 12),
              ErrorText(_error!),
            ],
          ],
        ),
      ),
      actions: [TextButton(onPressed: _leave, child: Text(l10n.close))],
    );
  }

  Widget _choice(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final choosing = _step == _Step.choosing;
    final profiles = _session.services.profiles;
    return AlertDialog(
      title: Text(l10n.deleteAccountTitle),
      contentPadding: const EdgeInsets.symmetric(vertical: 16),
      scrollable: true,
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              leading: Avatar(profiles: profiles, pubkey: _session.pubkey),
              title: ProfileName(profiles: profiles, pubkey: _session.pubkey),
              // without a name, the title is the npub
              subtitle: profiles.known(_session.pubkey)?.name == null
                  ? null
                  : Text(shortNpub(_session.pubkey)),
            ),
            RadioGroup<bool>(
              groupValue: _fromNostr,
              onChanged: _pick,
              child: Column(
                children: [
                  RadioListTile<bool>(
                    value: false,
                    enabled: choosing,
                    title: Text(l10n.deleteFromDevice),
                    subtitle: Text(l10n.deleteFromDeviceBody),
                  ),
                  RadioListTile<bool>(
                    value: true,
                    enabled: choosing,
                    title: Text(l10n.deleteFromNostr),
                    subtitle: Text(l10n.deleteFromNostrBody),
                  ),
                ],
              ),
            ),
            if (_fromNostr)
              CheckboxListTile(
                controlAffinity: ListTileControlAffinity.leading,
                enabled: choosing,
                value: _understood,
                onChanged: (understood) =>
                    setState(() => _understood = understood!),
                title: Text(l10n.deletionUnderstood),
              )
            else if (_session.backupDue)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 16, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _session.identityBackupDue
                            ? l10n.deleteNotBackedUp
                            : l10n.deleteDataKeyNotBackedUp,
                        style: TextStyle(color: scheme.error),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: choosing
                          ? () => showBackupDialog(context, _session)
                          : null,
                      child: Text(l10n.backUp),
                    ),
                  ],
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                child: ErrorText(_error!),
              ),
            if (!choosing)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
                child: LinearProgressIndicator(semanticsLabel: l10n.working),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _step == _Step.deleting
              ? null
              : () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: scheme.error,
            foregroundColor: scheme.onError,
          ),
          onPressed: choosing && (!_fromNostr || _understood) ? _delete : null,
          child: Text(l10n.delete),
        ),
      ],
    );
  }
}
