import 'dart:async';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip07/dostr_nip07.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:dostr_nip46/dostr_nip46.dart';
import 'package:dostr_nip49/dostr_nip49.dart';
import 'package:dostr_nip55/dostr_nip55.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../backup.dart';
import '../config.dart';
import '../data_keys/data_key_list.dart';
import '../services.dart';
import '../signers/client_metadata.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'link_text.dart';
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

enum _Mode { choose, backup, import, bunker, openSigner, nostrConnect }

/// Lets the user point at the signer of a key: their identity to log in, or
/// a data key.
class SignerForm extends StatefulWidget {
  /// How far the highlight of a choice reaches past the content on each side.
  /// What sits above or below the form is inset by as much to line up with it.
  static const gutter = 12.0;
  static const inset = EdgeInsets.symmetric(horizontal: gutter);

  final Services services;
  final KeyAxis axis;

  /// What a login screen says above the choices. Each step then takes its
  /// place with a title of its own, and goes back with the arrow of the app
  /// bar instead of a button.
  final Widget? intro;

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
    this.intro,
    this.allowCreate = false,
    this.backUpLater = false,
    this.identityPubkey,
    this.expectedPubkey,
    this.bunkerUrl,
  }) : assert(intro == null || axis == KeyAxis.identity);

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
  var _noSignerOpened = false;

  /// Completes when the user gives up on the signer [_run] waits for. Null
  /// once it is picked: its use cannot be taken back.
  Completer<void>? _cancel;
  final _secret = TextEditingController();
  final _password = TextEditingController();
  late final _bunkerUrl = TextEditingController(text: widget.bunkerUrl);

  LocalSignerFactory get _factory => widget.services.signerFactory;
  bool get _isData => widget.axis == KeyAxis.data;
  Nip46ClientMetadata get _client => _isData ? dataClient : identityClient;
  VoidCallback? get _onBackButton => widget.intro == null ? _back : null;

  /// Android has NIP-55 for this, which needs no relay.
  static bool get _canOpenSigner =>
      !Nip55SignerApp.isSupported &&
      defaultTargetPlatform != TargetPlatform.iOS;

  @override
  void dispose() {
    _stopWaiting();
    _secret.dispose();
    _password.dispose();
    _bunkerUrl.dispose();
    super.dispose();
  }

  void _stopWaiting() {
    _cancel?.complete();
    _cancel = null;
  }

  void _back() {
    setState(() {
      if (_cancel != null) _busy = false;
      _mode = _Mode.choose;
      _error = null;
      _copied = false;
    });
    _stopWaiting();
  }

  Future<void> _run(
    Future<PickedSigner> Function() pick, {
    bool creating = false,
  }) async {
    final l10n = context.l10n;
    final cancel = _cancel = Completer<void>();
    String? error;
    setState(() {
      _busy = true;
      _error = null;
      _creating = creating;
    });
    try {
      final picked = await pick();
      if (cancel.isCompleted) return await picked.signer.dispose();
      _cancel = null;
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
      error = e.message;
    } on ArgumentError catch (e) {
      error = '${e.message}';
    } on SignerRequestException catch (e) {
      error = l10n.signerDidNotAnswer('$e');
    } on BunkerConnectCancelledException {
      error = null;
    } on Nip49Exception {
      error = l10n.wrongPassword;
    } finally {
      if (mounted && !cancel.isCompleted) {
        setState(() {
          _cancel = null;
          _busy = false;
          _error = error;
        });
      }
    }
  }

  Future<PickedSigner> _import() async {
    final problem = context.l10n.notAPrivateKey;
    try {
      return await _readSecret();
    } on FormatException {
      throw FormatException(problem);
    }
  }

  bool get _isEncrypted => _secret.text.trim().startsWith('ncryptsec');

  Future<PickedSigner> _readSecret() async {
    final input = _secret.text.trim();
    if (_isEncrypted) {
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

  Future<PickedSigner> _bunker() async {
    final problem = context.l10n.notABunkerAddress;
    final BunkerConnection connection;
    try {
      connection = await widget.services.bunkers.connectWithBunkerUrl(
        _bunkerUrl.text.trim(),
        authCallback: widget.services.addBunkerAuthUrl,
        clientMetadata: _client,
        cancel: _cancel!.future,
      );
    } on ArgumentError {
      throw FormatException(problem);
    } on FormatException {
      throw FormatException(problem);
    }
    return _signerOf(connection);
  }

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

  void _showNostrConnect({bool open = false}) {
    final bunkers = widget.services.bunkers;
    final invitation = bunkers.createNostrConnect(
      relays: nostrConnectRelays.map(RelayUrl.parse).toList(),
      clientMetadata: _client,
    );
    setState(() {
      _nostrConnect = invitation;
      _noSignerOpened = false;
      _mode = open ? _Mode.openSigner : _Mode.nostrConnect;
    });
    if (open) _openSigner();
    _run(
      () async => _signerOf(
        await bunkers.connectWithNostrConnect(
          invitation,
          cancel: _cancel!.future,
        ),
      ),
    );
  }

  Future<void> _openSigner() async {
    final invitation = _nostrConnect!;
    final opened = await openInApp(Uri.parse(invitation.nostrConnectURL));
    if (!mounted || _nostrConnect != invitation) return;
    setState(() => _noSignerOpened = !opened);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final form = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_mode == _Mode.choose) ...[
          if (widget.intro case final intro?)
            Padding(padding: SignerForm.inset, child: intro),
          ..._choices(theme, l10n),
        ],
        Padding(
          padding: SignerForm.inset,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              ...switch (_mode) {
                _Mode.choose => const [],
                _Mode.backup => _backup(theme, l10n),
                _Mode.import => _importFields(theme, l10n),
                _Mode.bunker => _bunkerFields(theme, l10n),
                _Mode.openSigner => _openSignerFields(theme, l10n),
                _Mode.nostrConnect => _nostrConnectFields(theme, l10n),
              },
              if (!_creating) ..._status(l10n),
            ],
          ),
        ),
      ],
    );
    return PopScope(
      canPop: _mode == _Mode.choose,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: form,
    );
  }

  List<Widget> _stepTitle(ThemeData theme, String title, String hint) => [
    if (widget.intro != null) ...[
      Semantics(
        header: true,
        child: Text(title, style: theme.textTheme.headlineMedium),
      ),
      const SizedBox(height: 8),
      Text(hint, style: theme.textTheme.bodyLarge),
      const SizedBox(height: 20),
    ],
  ];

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
    if (_canOpenSigner)
      _Choice(
        icon: Icons.open_in_new,
        title: l10n.openMySigner,
        subtitle: _isData
            ? l10n.openMySignerDataHint
            : l10n.openMySignerIdentityHint,
        onTap: _busy ? null : () => _showNostrConnect(open: true),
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
          _BackButton(onPressed: _back),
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

  List<Widget> _importFields(ThemeData theme, AppLocalizations l10n) {
    final use = _busy || _secret.text.trim().isEmpty
        ? null
        : () => _run(_import);
    return [
      ..._stepTitle(theme, l10n.pasteNsecOrBackup, l10n.pasteNsecIdentityHint),
      TextField(
        controller: _secret,
        autofocus: true,
        obscureText: true,
        decoration: InputDecoration(
          labelText: _isData
              ? l10n.nsecOrNcryptsec
              : l10n.nsecNcryptsecOrBackup,
        ),
        textInputAction: _isEncrypted
            ? TextInputAction.next
            : TextInputAction.done,
        onChanged: (_) => setState(() {}),
        onSubmitted: _isEncrypted ? null : (_) => use?.call(),
      ),
      if (_isEncrypted) ...[
        const SizedBox(height: 12),
        TextField(
          controller: _password,
          obscureText: true,
          decoration: InputDecoration(labelText: l10n.password),
          onSubmitted: (_) => use?.call(),
        ),
      ],
      const SizedBox(height: 16),
      _Actions(
        onBack: _onBackButton,
        main: FilledButton(onPressed: use, child: Text(l10n.useThisKey)),
      ),
    ];
  }

  List<Widget> _bunkerFields(ThemeData theme, AppLocalizations l10n) {
    final connect = _busy || _bunkerUrl.text.trim().isEmpty
        ? null
        : () => _run(_bunker);
    return [
      ..._stepTitle(theme, l10n.pasteBunker, l10n.pasteBunkerIdentityHint),
      if (_isData) ...[
        Text(l10n.dataAccountInSigner),
        const SizedBox(height: 16),
      ],
      TextField(
        controller: _bunkerUrl,
        autofocus: true,
        decoration: InputDecoration(labelText: l10n.bunkerAddress),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => connect?.call(),
      ),
      const SizedBox(height: 16),
      _Actions(
        onBack: _onBackButton,
        main: FilledButton(onPressed: connect, child: Text(l10n.connect)),
      ),
    ];
  }

  List<Widget> _openSignerFields(ThemeData theme, AppLocalizations l10n) => [
    ..._stepTitle(theme, l10n.openMySigner, l10n.acceptInSigner),
    if (widget.intro == null) ...[
      Text(l10n.acceptInSigner, style: theme.textTheme.titleMedium),
      const SizedBox(height: 8),
    ],
    if (_isData) ...[Text(l10n.dataAccountInSigner), const SizedBox(height: 8)],
    if (_noSignerOpened) ...[
      ErrorText(l10n.noSignerOpened),
      const SizedBox(height: 8),
    ],
    Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilledButton.tonal(
          // an invitation serves once
          onPressed: _busy ? _openSigner : () => _showNostrConnect(open: true),
          child: Text(l10n.openAgain),
        ),
        if (kIsWeb || _noSignerOpened)
          TextButton(
            onPressed: () => openLink(Uri.parse(signerDownload)),
            child: Text(l10n.getPeridot),
          ),
      ],
    ),
    const SizedBox(height: 24),
    Text(l10n.orScanWithSigner, style: theme.textTheme.titleMedium),
    const SizedBox(height: 16),
    ..._invitation(l10n),
  ];

  List<Widget> _nostrConnectFields(ThemeData theme, AppLocalizations l10n) {
    return [
      ..._stepTitle(
        theme,
        l10n.showSignerQrCode,
        l10n.showSignerQrCodeIdentityHint,
      ),
      if (widget.intro == null) ...[
        Text(l10n.scanWithSigner, style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
      ],
      if (_isData) ...[
        Text(l10n.dataAccountInSigner),
        const SizedBox(height: 8),
      ],
      Text(l10n.waitsForSigner),
      const SizedBox(height: 16),
      ..._invitation(l10n),
    ];
  }

  List<Widget> _invitation(AppLocalizations l10n) {
    final url = _nostrConnect!.nostrConnectURL;
    return [
      Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          // the permissions make it denser than the other codes
          child: QrCodeView(data: url, size: 296),
        ),
      ),
      const SizedBox(height: 16),
      SecretBox(text: url, maxLines: 3),
      const SizedBox(height: 12),
      _Actions(
        onBack: _onBackButton,
        main: CopyButton(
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
  final VoidCallback? onBack;
  final Widget main;

  const _Actions({required this.onBack, required this.main});

  @override
  Widget build(BuildContext context) => switch (onBack) {
    null => main,
    final onBack => SplitActions(
      start: [_BackButton(onPressed: onBack)],
      end: main,
    ),
  };
}

class _BackButton extends StatelessWidget {
  final VoidCallback onPressed;

  const _BackButton({required this.onPressed});

  // the label lines up with the content, as the highlight reaches past it
  @override
  Widget build(BuildContext context) => Transform.translate(
    offset: const Offset(-SignerForm.gutter, 0),
    child: TextButton(onPressed: onPressed, child: Text(context.l10n.back)),
  );
}
