import 'dart:async';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip07/dostr_nip07.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:dostr_nip46/dostr_nip46.dart';
import 'package:dostr_nip49/dostr_nip49.dart';
import 'package:dostr_nip55/dostr_nip55.dart';
import 'package:material_ui/material_ui.dart';

import '../backup.dart';
import '../config.dart';
import '../data_keys/data_key_list.dart';
import '../services.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'qr_code.dart';
import 'secret_box.dart';
import 'theme.dart';

/// A signer the user picked, where its bunker is when it has one, the data
/// keys that came with an identity in its backup, and whether iolite just made
/// its key without the user saving it.
typedef PickedSigner = ({
  NostrSigner signer,
  BunkerPointer? bunker,
  List<NostrSigner> dataKeys,
  bool backupDue,
});

PickedSigner _picked(
  NostrSigner signer, {
  BunkerPointer? bunker,
  bool backupDue = false,
}) =>
    (signer: signer, bunker: bunker, dataKeys: const [], backupDue: backupDue);

enum _Mode { choose, backup, import, bunker, nostrConnect }

/// Lets the user point at the signer of a key: their identity to log in, or
/// a data key.
class SignerForm extends StatefulWidget {
  /// How far the highlight of a choice reaches past the content on each side.
  /// What sits above or below the form is inset by as much to line up with it.
  static const gutter = 12.0;
  static const inset = EdgeInsets.symmetric(horizontal: gutter);

  final Services services;
  final KeyAxis axis;

  /// Offers to create a key on this device. For data keys only: an identity
  /// is made elsewhere, with its profile.
  final bool allowCreate;

  /// The key created is used at once, and its backup is asked later.
  final bool backUpLater;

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
    this.backUpLater = false,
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

  /// The last action made a key at once: its progress and its error show
  /// under its button.
  var _creating = false;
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

  Future<void> _run(
    Future<PickedSigner> Function() pick, {
    bool creating = false,
  }) async {
    final l10n = context.l10n;
    setState(() {
      _busy = true;
      _error = null;
      _creating = creating;
    });
    try {
      final picked = await pick();
      final pubkey = picked.signer.publicKey;
      final problem = pubkey == widget.identityPubkey
          ? l10n.isYourIdentity
          : widget.expectedPubkey != null && widget.expectedPubkey != pubkey
          ? l10n.notTheListedKey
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
      _error = l10n.signerDidNotAnswer('$e');
    } on BunkerConnectCancelledException {
      _error = null;
    } on Nip49Exception {
      _error = l10n.wrongPassword;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<PickedSigner> _import() async {
    final input = _secret.text.trim();
    if (input.startsWith('ncryptsec')) {
      final privateKey = await Ncryptsec.decode(input).decrypt(_password.text);
      return _picked(_factory.create(privateKey));
    }
    final signers = privateKeysIn(input).map(_factory.create).toList();
    if (!_isData) {
      return (
        signer: signers.first,
        bunker: null,
        dataKeys: signers.sublist(1),
        backupDue: false,
      );
    }
    // a whole backup may be pasted where one of its data keys is expected
    final expected = widget.expectedPubkey;
    return _picked(
      signers.firstWhere(
        (signer) => expected == null
            ? signer.publicKey != widget.identityPubkey
            : signer.publicKey == expected,
        orElse: () => signers.first,
      ),
    );
  }

  Future<PickedSigner> _signerApp() async {
    final login = await const Nip55SignerApp().login();
    return _picked(
      Nip55Signer(
        publicKey: login.pubkey,
        signerApp: Nip55SignerApp(package: login.package),
      ),
    );
  }

  Future<PickedSigner> _extension() async =>
      _picked(await Nip07Signer.connect());

  Future<PickedSigner> _bunker() async => _signerOf(
    await widget.services.bunkers.connectWithBunkerUrl(
      _bunkerUrl.text.trim(),
      authCallback: widget.services.addBunkerAuthUrl,
      clientMetadata: clientMetadata,
    ),
  );

  Future<PickedSigner> _signerOf(BunkerConnection connection) async => _picked(
    await widget.services.bunkers.createSigner(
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
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_mode == _Mode.choose) ..._choices(theme, l10n),
        Padding(
          padding: SignerForm.inset,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              ...switch (_mode) {
                _Mode.choose => const [],
                _Mode.backup => _backup(theme, l10n),
                _Mode.import => _importFields(l10n),
                _Mode.bunker => _bunkerFields(l10n),
                _Mode.nostrConnect => _nostrConnectFields(theme, l10n),
              },
              if (!_creating) ..._status(l10n),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _status(AppLocalizations l10n) => [
    if (_error != null) ...[const SizedBox(height: 12), ErrorText(_error!)],
    if (_busy) ...[
      const SizedBox(height: 16),
      LinearProgressIndicator(semanticsLabel: l10n.working),
    ],
  ];

  List<Widget> _choices(ThemeData theme, AppLocalizations l10n) => [
    if (widget.allowCreate)
      Padding(
        padding: SignerForm.inset,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton.icon(
              icon: const Icon(Icons.add),
              label: Text(l10n.createKeyOnDevice),
              onPressed: _busy
                  ? null
                  : widget.backUpLater
                  ? () => _run(
                      () async => _picked(
                        _factory.createWithNewKeyPair(),
                        backupDue: true,
                      ),
                      creating: true,
                    )
                  : () => setState(() {
                      _created = _factory.generateKeyPair();
                      _mode = _Mode.backup;
                    }),
            ),
            const SizedBox(height: 8),
            Text(
              widget.backUpLater
                  ? l10n.createKeyBackUpLaterHint
                  : l10n.createKeyOnDeviceHint,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
            if (_creating) ..._status(l10n),
            const SizedBox(height: 24),
            Semantics(
              header: true,
              child: Text(
                l10n.orUseExistingKey,
                style: theme.textTheme.titleMedium,
              ),
            ),
            const SizedBox(height: 4),
          ],
        ),
      ),
    if (Nip55SignerApp.isSupported)
      _Choice(
        icon: Icons.phone_android,
        title: l10n.useSignerApp,
        subtitle: _isData ? l10n.signerAppDataHint : l10n.signerAppIdentityHint,
        onTap: _busy ? null : () => _run(_signerApp),
      ),
    if (Nip07Signer.isAvailable)
      _Choice(
        icon: Icons.extension_outlined,
        title: l10n.useExtension,
        subtitle: _isData ? l10n.extensionDataHint : l10n.extensionIdentityHint,
        onTap: _busy ? null : () => _run(_extension),
      ),
    _Choice(
      icon: Icons.qr_code,
      title: l10n.showSignerQrCode,
      subtitle: _isData
          ? l10n.showSignerQrCodeDataHint
          : l10n.showSignerQrCodeIdentityHint,
      onTap: _busy ? null : _showNostrConnect,
    ),
    _Choice(
      icon: Icons.link,
      title: l10n.pasteBunker,
      subtitle: _isData
          ? l10n.pasteBunkerDataHint
          : l10n.pasteBunkerIdentityHint,
      onTap: () => setState(() => _mode = _Mode.bunker),
    ),
    _Choice(
      icon: Icons.password,
      title: _isData ? l10n.pasteNsec : l10n.pasteNsecOrBackup,
      subtitle: _isData ? l10n.pasteNsecDataHint : l10n.pasteNsecIdentityHint,
      onTap: () => setState(() => _mode = _Mode.import),
    ),
  ];

  List<Widget> _backup(ThemeData theme, AppLocalizations l10n) {
    final nsec = Nsec(_created!.privateKey).encode();
    final use = _busy
        ? null
        : () =>
              _run(() async => _picked(_factory.create(_created!.privateKey)));
    return [
      Text(l10n.saveKeyBeforeContinue, style: theme.textTheme.titleMedium),
      const SizedBox(height: 8),
      Text(l10n.dataKeyBackupBody),
      const SizedBox(height: 16),
      SecretBox(text: nsec, masked: true),
      const SizedBox(height: 12),
      SplitActions(
        start: [
          TextButton(onPressed: _back, child: Text(l10n.back)),
          CopyButton(
            text: nsec,
            label: l10n.copyNsec,
            copied: _copied,
            onCopied: () => setState(() => _copied = true),
            prominent: true,
          ),
        ],
        end: _copied
            ? FilledButton(onPressed: use, child: Text(l10n.savedIt))
            : FilledButton.tonal(onPressed: use, child: Text(l10n.savedIt)),
      ),
    ];
  }

  List<Widget> _importFields(AppLocalizations l10n) => [
    TextField(
      controller: _secret,
      autofocus: true,
      obscureText: true,
      decoration: InputDecoration(
        labelText: _isData ? l10n.nsecOrNcryptsec : l10n.nsecNcryptsecOrBackup,
      ),
      onChanged: (_) => setState(() {}),
    ),
    if (_secret.text.trim().startsWith('ncryptsec')) ...[
      const SizedBox(height: 12),
      TextField(
        controller: _password,
        obscureText: true,
        decoration: InputDecoration(labelText: l10n.password),
      ),
    ],
    const SizedBox(height: 16),
    _Actions(
      onBack: _back,
      action: l10n.useThisKey,
      onAction: _busy ? null : () => _run(_import),
    ),
  ];

  List<Widget> _bunkerFields(AppLocalizations l10n) => [
    if (_isData) ...[
      Text(l10n.dataAccountInSigner),
      const SizedBox(height: 16),
    ],
    TextField(
      controller: _bunkerUrl,
      autofocus: true,
      decoration: InputDecoration(labelText: l10n.bunkerAddress),
    ),
    const SizedBox(height: 16),
    _Actions(
      onBack: _back,
      action: l10n.connect,
      onAction: _busy ? null : () => _run(_bunker),
    ),
  ];

  List<Widget> _nostrConnectFields(ThemeData theme, AppLocalizations l10n) {
    final url = _nostrConnect!.nostrConnectURL;
    return [
      Text(l10n.scanWithSigner, style: theme.textTheme.titleMedium),
      const SizedBox(height: 8),
      if (_isData) ...[
        Text(l10n.dataAccountInSigner),
        const SizedBox(height: 8),
      ],
      Text(l10n.waitsForSigner),
      const SizedBox(height: 16),
      Center(child: QrCodeView(data: url)),
      const SizedBox(height: 16),
      SecretBox(text: url, maxLines: 3),
      const SizedBox(height: 12),
      SplitActions(
        start: [TextButton(onPressed: _back, child: Text(l10n.back))],
        end: CopyButton(
          text: url,
          label: l10n.copyAddress,
          copied: _copied,
          onCopied: () => setState(() => _copied = true),
        ),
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
    contentPadding: SignerForm.inset,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    // a compact density would narrow the gap that KeyRole lines up with
    visualDensity: VisualDensity(
      vertical: Theme.of(context).visualDensity.vertical,
    ),
    horizontalTitleGap: KeyRole.gap,
    leading: Icon(icon, size: KeyRole.markWidth),
    title: Text(title),
    subtitle: Text(subtitle),
    // the glyph leaves a third of its box empty on the right
    trailing: Transform.translate(
      offset: const Offset(8, 0),
      child: const Icon(Icons.chevron_right),
    ),
    enabled: onTap != null,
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
  Widget build(BuildContext context) => SplitActions(
    start: [TextButton(onPressed: onBack, child: Text(context.l10n.back))],
    end: FilledButton(onPressed: onAction, child: Text(action)),
  );
}
