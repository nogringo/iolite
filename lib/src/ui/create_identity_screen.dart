import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:material_ui/material_ui.dart';

import '../config.dart';
import '../identity_creation.dart';
import '../services.dart';
import 'centered_scroll.dart';
import 'form_widgets.dart';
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
  KeyPair? _key;
  var _busy = false;
  var _copied = false;
  var _showKey = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _relays.dispose();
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
        () => _error = invalid == null
            ? 'Give at least one relay.'
            : '"$invalid" is not a relay address.',
      );
      return;
    }
    setState(() {
      _error = null;
      // kept when the user comes back to change a relay
      _key ??= widget.services.signerFactory.generateKeyPair();
      _showKey = true;
    });
  }

  Future<void> _create() async {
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
      _error =
          '${e.message} Check the relays and your connection, then try '
          'again.';
    } on FormatException catch (e) {
      _error = e.message;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(),
      body: SafeArea(
        child: CenteredScroll(
          maxWidth: 440,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const KeyMark(KeyAxis.identity),
                  const SizedBox(width: 12),
                  Semantics(
                    header: true,
                    child: Text(
                      _showKey ? 'Save your key' : 'Create an identity',
                      style: theme.textTheme.headlineMedium,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              ..._showKey ? _keyStep() : _formStep(),
              if (_error != null) ...[
                const SizedBox(height: 12),
                ErrorText(_error!),
              ],
              if (_busy) ...[
                const SizedBox(height: 16),
                const LinearProgressIndicator(semanticsLabel: 'Working'),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _formStep() => [
    const Text(
      'An identity is a key. Its public half is your address on Nostr, and '
      'no server holds the account.',
    ),
    const SizedBox(height: 20),
    TextField(
      controller: _name,
      autofocus: true,
      textCapitalization: TextCapitalization.words,
      decoration: const InputDecoration(
        labelText: 'Name',
        helperText: 'What others see. You can leave it empty.',
      ),
    ),
    const SizedBox(height: 16),
    TextField(
      controller: _relays,
      minLines: 2,
      maxLines: 5,
      decoration: const InputDecoration(
        labelText: 'Relays',
        helperText:
            'Where your profile lives and where others send you messages. '
            'One per line.',
        helperMaxLines: 2,
      ),
    ),
    const SizedBox(height: 20),
    Align(
      alignment: Alignment.centerRight,
      child: FilledButton(onPressed: _next, child: const Text('Continue')),
    ),
  ];

  List<Widget> _keyStep() {
    final nsec = Nsec(_key!.privateKey).encode();
    return [
      const Text(
        'This nsec is your identity: whoever has it can write as you, and '
        'nobody can reset it. Save it in your password manager now.',
      ),
      const SizedBox(height: 16),
      SecretBox(text: nsec),
      const SizedBox(height: 12),
      const Text(
        'iolite keeps it on this device. For more safety you can later move '
        'it into a signer app or a bunker, and log in through that.',
      ),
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
            child: const Text('Back'),
          ),
          CopyButton(
            text: nsec,
            label: 'Copy nsec',
            copied: _copied,
            onCopied: () => setState(() => _copied = true),
          ),
        ],
        end: FilledButton(
          onPressed: _busy ? null : _create,
          child: const Text('I saved it'),
        ),
      ),
    ];
  }
}
