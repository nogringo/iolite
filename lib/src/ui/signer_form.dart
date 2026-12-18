import 'dart:async';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip07/dostr_nip07.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:dostr_nip46/dostr_nip46.dart';
import 'package:dostr_nip49/dostr_nip49.dart';
import 'package:dostr_nip55/dostr_nip55.dart';
import 'package:material_ui/material_ui.dart';

import '../config.dart';
import '../data_keys/data_key_list.dart';
import '../services.dart';
import 'qr_code.dart';
import 'secret_box.dart';
import 'theme.dart';

/// A signer the user picked, and where its bunker is when it has one.
typedef PickedSigner = ({NostrSigner signer, BunkerPointer? bunker});

enum _Mode { choose, backup, import, bunker, nostrConnect }

/// Lets the user point at the signer of a key: their identity to log in, or
/// a data key.
class SignerForm extends StatefulWidget {
  final Services services;
  final KeyAxis axis;

  /// Offers to create a key on this device. For data keys only: an identity
  /// is made elsewhere, with its profile.
  final bool allowCreate;

  /// The identity, which a data key must not be.
  final String? identityPubkey;

  /// The only pubkey accepted, for a key the list already names.
  final String? expectedPubkey;

  final String? bunkerUrl;
  final Future<void> Function(PickedSigner picked) onSigner;

  const SignerForm({
    super.key,
    required this.services,
    required this.axis,
    required this.onSigner,
    this.allowCreate = false,
    this.identityPubkey,
    this.expectedPubkey,
    this.bunkerUrl,
  });

  @override
  State<SignerForm> createState() => _SignerFormState();
}

class _SignerFormState extends State<SignerForm> {
  var _mode = _Mode.choose;
  var _busy = false;
  var _copied = false;
  String? _error;
  KeyPair? _created;
  NostrConnect? _nostrConnect;
  Completer<void>? _cancel;
  final _secret = TextEditingController();
  final _password = TextEditingController();
  late final _bunkerUrl = TextEditingController(text: widget.bunkerUrl);

  LocalSignerFactory get _factory => widget.services.signerFactory;
  bool get _isData => widget.axis == KeyAxis.data;

  @override
  void dispose() {
    _stopWaiting();
    _secret.dispose();
    _password.dispose();
    _bunkerUrl.dispose();
    super.dispose();
  }

  void _stopWaiting() {
    final cancel = _cancel;
    _cancel = null;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  void _back() {
    _stopWaiting();
    setState(() {
      _mode = _Mode.choose;
      _error = null;
      _copied = false;
    });
  }

  Future<void> _run(Future<PickedSigner> Function() pick) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final picked = await pick();
      final pubkey = picked.signer.publicKey;
      final problem = pubkey == widget.identityPubkey
          ? 'This is your identity. In your signer, switch to the account you '
                'keep for data, then try again.'
          : widget.expectedPubkey != null && widget.expectedPubkey != pubkey
          ? 'This is not the key your list names. Pick the matching account.'
          : null;
      if (problem != null) {
        await picked.signer.dispose();
        throw FormatException(problem);
      }
      await widget.onSigner(picked);
    } on FormatException catch (e) {
      _error = e.message;
    } on ArgumentError catch (e) {
      _error = '${e.message}';
    } on SignerRequestException catch (e) {
      _error = 'The signer did not answer the request: $e';
    } on BunkerConnectCancelledException {
      _error = null;
    } on Nip49Exception {
      _error = 'Wrong password, or a damaged ncryptsec.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<PickedSigner> _import() async {
    final input = _secret.text.trim();
    final privateKey = input.startsWith('ncryptsec')
        ? await Ncryptsec.decode(input).decrypt(_password.text)
        : Nsec.decode(input).privateKey;
    return (signer: _factory.create(privateKey), bunker: null);
  }

  Future<PickedSigner> _signerApp() async {
    final login = await const Nip55SignerApp().login();
    return (
      signer: Nip55Signer(
        publicKey: login.pubkey,
        signerApp: Nip55SignerApp(package: login.package),
      ),
      bunker: null,
    );
  }

  Future<PickedSigner> _extension() async =>
      (signer: await Nip07Signer.connect(), bunker: null);

  Future<PickedSigner> _bunker() async => _signerOf(
    await widget.services.bunkers.connectWithBunkerUrl(
      _bunkerUrl.text.trim(),
      authCallback: widget.services.addBunkerAuthUrl,
      clientMetadata: clientMetadata,
    ),
  );

  Future<PickedSigner> _signerOf(BunkerConnection connection) async => (
    signer: await widget.services.bunkers.createSigner(
      connection,
      authCallback: widget.services.addBunkerAuthUrl,
    ),
    bunker: BunkerPointer(
      remotePubkey: connection.remotePubkey,
      relays: connection.relays,
    ),
  );

  void _showNostrConnect() {
    final bunkers = widget.services.bunkers;
    final invitation = bunkers.createNostrConnect(
      relays: nostrConnectRelays.map(RelayUrl.parse).toList(),
      clientMetadata: clientMetadata,
    );
    final cancel = _cancel = Completer<void>();
    setState(() {
      _nostrConnect = invitation;
      _mode = _Mode.nostrConnect;
    });
    _run(
      () async => _signerOf(
        await bunkers.connectWithNostrConnect(
          invitation,
          cancel: cancel.future,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ...switch (_mode) {
          _Mode.choose => _choices(),
          _Mode.backup => _backup(theme),
          _Mode.import => _importFields(),
          _Mode.bunker => _bunkerFields(),
          _Mode.nostrConnect => _nostrConnectFields(theme),
        },
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
        ],
        if (_busy) ...[
          const SizedBox(height: 16),
          const LinearProgressIndicator(),
        ],
      ],
    );
  }

  List<Widget> _choices() => [
    if (widget.allowCreate)
      _Choice(
        icon: Icons.add_circle_outline,
        title: 'Create a key on this device',
        subtitle: 'Fastest. You save its nsec in your password manager.',
        onTap: () => setState(() {
          _created = _factory.generateKeyPair();
          _mode = _Mode.backup;
        }),
      ),
    if (Nip55SignerApp.isSupported)
      _Choice(
        icon: Icons.phone_android,
        title: 'Use a signer app',
        subtitle: _isData
            ? 'Pick the account you keep for data, not your identity.'
            : 'Your key stays in the signer app.',
        onTap: _busy ? null : () => _run(_signerApp),
      ),
    if (Nip07Signer.isAvailable)
      _Choice(
        icon: Icons.extension_outlined,
        title: 'Use the browser extension',
        subtitle: _isData
            ? 'Switch the extension to your data account first.'
            : 'Your key stays in the extension.',
        onTap: _busy ? null : () => _run(_extension),
      ),
    _Choice(
      icon: Icons.router_outlined,
      title: 'Connect a bunker',
      subtitle: 'Paste the bunker:// address your signer gives you.',
      onTap: () => setState(() => _mode = _Mode.bunker),
    ),
    _Choice(
      icon: Icons.link,
      title: 'Let a signer connect to iolite',
      subtitle: 'iolite shows a QR code and an address for your signer.',
      onTap: _busy ? null : _showNostrConnect,
    ),
    _Choice(
      icon: Icons.password,
      title: 'Paste an nsec',
      subtitle: _isData
          ? 'For a data key you already saved. Also takes an ncryptsec.'
          : 'Least safe: iolite then holds the key of your profile.',
      onTap: () => setState(() => _mode = _Mode.import),
    ),
  ];

  List<Widget> _backup(ThemeData theme) {
    final nsec = Nsec(_created!.privateKey).encode();
    return [
      Text(
        'Save this key before you continue',
        style: theme.textTheme.titleMedium,
      ),
      const SizedBox(height: 8),
      const Text(
        'It opens the copies of the messages you send, your drafts and your '
        'read markers. iolite never publishes it, so your password manager is '
        'the only way to get it back on another device.',
      ),
      const SizedBox(height: 16),
      SecretBox(text: nsec),
      const SizedBox(height: 12),
      Row(
        children: [
          TextButton(onPressed: _back, child: const Text('Back')),
          CopyButton(
            text: nsec,
            label: 'Copy nsec',
            copied: _copied,
            onCopied: () => setState(() => _copied = true),
          ),
          const Spacer(),
          FilledButton(
            onPressed: _busy
                ? null
                : () => _run(
                    () async => (
                      signer: _factory.create(_created!.privateKey),
                      bunker: null,
                    ),
                  ),
            child: const Text('I saved it'),
          ),
        ],
      ),
    ];
  }

  List<Widget> _importFields() => [
    TextField(
      controller: _secret,
      autofocus: true,
      obscureText: true,
      decoration: const InputDecoration(labelText: 'nsec or ncryptsec'),
      onChanged: (_) => setState(() {}),
    ),
    if (_secret.text.trim().startsWith('ncryptsec')) ...[
      const SizedBox(height: 12),
      TextField(
        controller: _password,
        obscureText: true,
        decoration: const InputDecoration(labelText: 'Password'),
      ),
    ],
    const SizedBox(height: 16),
    _Actions(
      onBack: _back,
      action: 'Use this key',
      onAction: _busy ? null : () => _run(_import),
    ),
  ];

  List<Widget> _bunkerFields() => [
    TextField(
      controller: _bunkerUrl,
      autofocus: true,
      decoration: const InputDecoration(labelText: 'bunker:// address'),
    ),
    const SizedBox(height: 16),
    _Actions(
      onBack: _back,
      action: 'Connect',
      onAction: _busy ? null : () => _run(_bunker),
    ),
  ];

  List<Widget> _nostrConnectFields(ThemeData theme) {
    final url = _nostrConnect!.nostrConnectURL;
    return [
      Text(
        'Scan this with your signer, or paste the address into it',
        style: theme.textTheme.titleMedium,
      ),
      const SizedBox(height: 8),
      const Text('iolite waits here until the signer connects.'),
      const SizedBox(height: 16),
      Center(child: QrCodeView(data: url)),
      const SizedBox(height: 16),
      SecretBox(text: url, maxLines: 3),
      const SizedBox(height: 12),
      Row(
        children: [
          TextButton(onPressed: _back, child: const Text('Back')),
          const Spacer(),
          CopyButton(
            text: url,
            label: 'Copy address',
            copied: _copied,
            onCopied: () => setState(() => _copied = true),
          ),
        ],
      ),
    ];
  }
}

class _Choice extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  const _Choice({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Icon(icon),
    title: Text(title),
    subtitle: Text(subtitle),
    onTap: onTap,
  );
}

class _Actions extends StatelessWidget {
  final VoidCallback onBack;
  final String action;
  final VoidCallback? onAction;

  const _Actions({
    required this.onBack,
    required this.action,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) => Row(
    children: [
      TextButton(onPressed: onBack, child: const Text('Back')),
      const Spacer(),
      FilledButton(onPressed: onAction, child: Text(action)),
    ],
  );
}
