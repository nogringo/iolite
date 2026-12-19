import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../config.dart';
import '../identity_creation.dart';
import '../services.dart';
import 'centered_scroll.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'relay_note.dart';
import 'relays_dialog.dart';
import 'secret_box.dart';
import 'theme.dart';

/// Makes a new identity: a name, the relays that hold it, and a key that
/// iolite keeps on this device.
class CreateIdentityScreen extends StatefulWidget {
  final Services services;

  const CreateIdentityScreen({super.key, required this.services});

  @override
  State<CreateIdentityScreen> createState() => _CreateIdentityScreenState();
}

class _CreateIdentityScreenState extends State<CreateIdentityScreen> {
  final _name = TextEditingController();
  List<String> _relays = fallbackRelays;
  KeyPair? _key;
  var _busy = false;
  var _copied = false;
  var _showKey = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _next() => setState(() {
    // kept when the user comes back to change a relay
    _key ??= widget.services.signerFactory.generateKeyPair();
    _showKey = true;
  });

  void _backToForm() => setState(() {
    _showKey = false;
    _error = null;
  });

  void _editRelays() {
    final l10n = context.l10n;
    showRelaysDialog(
      context,
      title: l10n.relays,
      helper: l10n.identityRelaysHelper,
      initial: _relays,
      recommended: fallbackRelays,
      check: (relay) => noteIfSilent(widget.services.relayManager, relay, l10n),
      onSave: (relays) async => setState(() => _relays = relays),
    );
  }

  Future<void> _create() async {
    final l10n = context.l10n;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.services.createIdentity(
        privateKey: _key!.privateKey,
        name: _name.text.trim(),
        relays: _relays,
      );
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    } on IdentityNotPublishedException catch (e) {
      _error = l10n.identityNotPublished(e.reasons.join('. '));
    } on FormatException catch (e) {
      _error = e.message;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return PopScope(
      canPop: !_showKey,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_busy) _backToForm();
      },
      child: Scaffold(
        appBar: AppBar(),
        body: SafeArea(
          child: CenteredScroll(
            maxWidth: 440,
            alignment: const Alignment(0, -0.2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const KeyMark(KeyAxis.identity),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          _showKey ? l10n.saveYourKey : l10n.createIdentity,
                          style: theme.textTheme.headlineMedium,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  _showKey ? l10n.nsecIsIdentity : l10n.identityIntro,
                  style: theme.textTheme.bodyLarge,
                ),
                ..._showKey ? _keyStep(l10n) : _formStep(l10n),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  ErrorText(_error!),
                ],
                if (_busy) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(semanticsLabel: l10n.working),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _formStep(AppLocalizations l10n) => [
    const SizedBox(height: 20),
    TextField(
      controller: _name,
      autofocus: true,
      textCapitalization: TextCapitalization.words,
      onSubmitted: (_) => _next(),
      decoration: InputDecoration(
        labelText: l10n.name,
        helperText: l10n.nameHelper,
      ),
    ),
    const SizedBox(height: 16),
    Row(
      children: [
        Expanded(
          child: Text(
            l10n.relaysSummary(
              _relays
                  .map((relay) => relay.replaceFirst('wss://', ''))
                  .join(', '),
            ),
          ),
        ),
        TextButton(
          onPressed: _editRelays,
          child: Text(
            l10n.edit,
            semanticsLabel: '${l10n.edit}, ${l10n.relays}',
          ),
        ),
      ],
    ),
    const SizedBox(height: 20),
    Align(
      alignment: Alignment.centerRight,
      child: FilledButton(onPressed: _next, child: Text(l10n.continueAction)),
    ),
  ];

  List<Widget> _keyStep(AppLocalizations l10n) {
    final nsec = Nsec(_key!.privateKey).encode();
    final create = _busy ? null : _create;
    return [
      const SizedBox(height: 16),
      SecretBox(text: nsec, masked: true),
      const SizedBox(height: 12),
      Text(
        kIsWeb ? l10n.nsecKeptInBrowser : l10n.nsecKeptOnDevice,
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
      const SizedBox(height: 16),
      SplitActions(
        start: [
          CopyButton(
            text: nsec,
            label: l10n.copyNsec,
            copied: _copied,
            onCopied: () => setState(() => _copied = true),
            prominent: true,
          ),
        ],
        end: _copied
            ? FilledButton(onPressed: create, child: Text(l10n.savedItCreate))
            : FilledButton.tonal(
                onPressed: create,
                child: Text(l10n.savedItCreate),
              ),
      ),
    ];
  }
}
