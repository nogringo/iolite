import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:material_ui/material_ui.dart';

import '../config.dart';
import '../identity_creation.dart';
import '../services.dart';
import 'centered_scroll.dart';
import 'form_widgets.dart';
import 'l10n.dart';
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
  final _relays = TextEditingController(text: fallbackRelays.join('\n'));
  final _relaysFocus = FocusNode();
  KeyPair? _key;
  var _busy = false;
  var _copied = false;
  var _showKey = false;
  var _editRelays = false;
  String? _relaysError;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _relays.dispose();
    _relaysFocus.dispose();
    super.dispose();
  }

  List<String> get _relayList => [
    for (final line in _relays.text.split('\n'))
      if (line.trim().isNotEmpty) line.trim(),
  ];

  void _next() {
    final relays = _relayList;
    final invalid = relays
        .where((relay) => RelayUrl.tryParse(relay) == null)
        .firstOrNull;
    if (relays.isEmpty || invalid != null) {
      setState(
        () => _relaysError = invalid == null
            ? context.l10n.giveOneRelay
            : context.l10n.notARelayAddress(invalid),
      );
      _relaysFocus.requestFocus();
      return;
    }
    setState(() {
      // kept when the user comes back to change a relay
      _key ??= widget.services.signerFactory.generateKeyPair();
      _showKey = true;
    });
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
        relays: _relayList,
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
    return Scaffold(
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
    if (_editRelays)
      TextField(
        controller: _relays,
        focusNode: _relaysFocus,
        minLines: 2,
        maxLines: 5,
        onChanged: (_) {
          if (_relaysError != null) setState(() => _relaysError = null);
        },
        decoration: InputDecoration(
          labelText: l10n.relays,
          helperText: l10n.identityRelaysHelper,
          helperMaxLines: 2,
          errorText: _relaysError,
          errorMaxLines: 3,
        ),
      )
    else
      Row(
        children: [
          Expanded(
            child: Text(
              l10n.relaysSummary(
                _relayList
                    .map((relay) => relay.replaceFirst('wss://', ''))
                    .join(', '),
              ),
            ),
          ),
          TextButton(
            onPressed: () {
              setState(() => _editRelays = true);
              _relaysFocus.requestFocus();
            },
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
    return [
      const SizedBox(height: 16),
      SecretBox(text: nsec),
      const SizedBox(height: 12),
      Text(l10n.nsecKeptOnDevice),
      const SizedBox(height: 16),
      SplitActions(
        start: [
          TextButton(
            onPressed: _busy
                ? null
                : () => setState(() {
                    _showKey = false;
                    _error = null;
                  }),
            child: Text(l10n.back),
          ),
          CopyButton(
            text: nsec,
            label: l10n.copyNsec,
            copied: _copied,
            onCopied: () => setState(() => _copied = true),
          ),
        ],
        end: FilledButton(
          onPressed: _busy ? null : _create,
          child: Text(l10n.savedIt),
        ),
      ),
    ];
  }
}
