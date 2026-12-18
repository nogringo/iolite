import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data_keys/data_key_list.dart';
import '../profiles.dart';
import '../services.dart';
import '../signers/signer_codec.dart';
import 'centered_scroll.dart';
import 'l10n.dart';
import 'profile_widgets.dart';
import 'qr_code.dart';
import 'secret_box.dart';
import 'signer_form.dart';
import 'theme.dart';

/// Who signs what, and where the data lives.
class KeysScreen extends StatelessWidget {
  final Session session;

  const KeysScreen({super.key, required this.session});

  Profiles get _profiles => session.services.profiles;

  Future<void> _addKey(
    BuildContext context, {
    required String title,
    required String body,
    required Future<void> Function(PickedSigner picked) onKey,
    DataKey? expected,
  }) => showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(body),
              const SizedBox(height: 12),
              SignerForm(
                services: session.services,
                axis: KeyAxis.data,
                allowCreate: expected == null,
                identityPubkey: session.pubkey,
                expectedPubkey: expected?.pubkey,
                bunkerUrl: session.list.bunkers[expected?.pubkey]?.url,
                onSigner: (key) async {
                  await onKey(key);
                  if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text(dialogContext.l10n.cancel),
        ),
      ],
    ),
  );

  Future<void> _editRelays(BuildContext context) async {
    final relays = await showDialog<List<String>>(
      context: context,
      builder: (_) => _RelaysDialog(initial: session.list.relays),
    );
    if (relays != null) await session.setDataRelays(relays);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final theme = Theme.of(context);
      final l10n = context.l10n;
      final signers = session.dataSigners!;
      final keys = session.list.keysOf(kDmScope).toList();
      return Scaffold(
        appBar: AppBar(title: Text(l10n.keysAndRelays)),
        body: CenteredScroll(
          maxWidth: 620,
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
          alignment: Alignment.topCenter,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Heading(
                axis: KeyAxis.identity,
                title: l10n.identity,
                body: l10n.identityRole,
              ),
              _IdentityTile(profiles: _profiles, pubkey: session.pubkey),
              const SizedBox(height: 28),
              _Heading(
                axis: KeyAxis.data,
                title: l10n.dataKeys,
                body: l10n.dataKeysRole,
              ),
              for (final key in keys)
                _DataKeyTile(
                  label: shortNpub(key.pubkey),
                  dataKey: key,
                  kind: SignerCodec.kindOf(signers.signerOf(key.pubkey)),
                  nsec: switch (SignerCodec.privateKeyOf(
                    signers.signerOf(key.pubkey),
                  )) {
                    final String privateKey => Nsec(privateKey).encode(),
                    null => null,
                  },
                  onReach: () => _addKey(
                    context,
                    title: l10n.addKeyToDeviceTitle,
                    body: l10n.addKeyToDeviceBody(shortNpub(key.pubkey)),
                    expected: key,
                    onKey: (found) => session.reachDataKey(found.signer),
                  ),
                  onRotate: () => _addKey(
                    context,
                    title: l10n.replaceKeyTitle,
                    body: l10n.replaceKeyBody,
                    onKey: (next) => session.rotate(
                      key.pubkey,
                      next.signer,
                      bunker: next.bunker,
                    ),
                  ),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.add, size: 18),
                  label: Text(l10n.addSecondKey),
                  onPressed: () => _addKey(
                    context,
                    title: l10n.addDataKey,
                    body: l10n.secondKeyBody,
                    onKey: (key) =>
                        session.addDataKey(key.signer, bunker: key.bunker),
                  ),
                ),
              ),
              const SizedBox(height: 28),
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        l10n.dataRelays,
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _editRelays(context),
                    child: Text(l10n.edit),
                  ),
                ],
              ),
              Text(l10n.dataRelaysBody),
              const SizedBox(height: 8),
              for (final relay in session.chat?.dataRelays ?? const [])
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(relay),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _Heading extends StatelessWidget {
  final KeyAxis axis;
  final String title;
  final String body;

  const _Heading({required this.axis, required this.title, required this.body});

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          KeyMark(axis),
          const SizedBox(width: 12),
          Semantics(
            header: true,
            child: Text(title, style: Theme.of(context).textTheme.titleLarge),
          ),
        ],
      ),
      const SizedBox(height: 6),
      Text(body),
      const SizedBox(height: 8),
    ],
  );
}

/// The identity, and its npub to hand to whoever wants to write to it.
class _IdentityTile extends StatefulWidget {
  final Profiles profiles;
  final String pubkey;

  const _IdentityTile({required this.profiles, required this.pubkey});

  @override
  State<_IdentityTile> createState() => _IdentityTileState();
}

class _IdentityTileState extends State<_IdentityTile> {
  var _copied = false;

  String get _npub => Npub(widget.pubkey).encode();

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Avatar(profiles: widget.profiles, pubkey: widget.pubkey),
    title: ProfileName(profiles: widget.profiles, pubkey: widget.pubkey),
    subtitle: Text(shortNpub(widget.pubkey)),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          liveRegion: _copied,
          child: IconButton(
            tooltip: _copied ? context.l10n.copied : context.l10n.copyNpub,
            icon: Icon(_copied ? Icons.check : Icons.copy),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: _npub));
              if (mounted) setState(() => _copied = true);
            },
          ),
        ),
        IconButton(
          tooltip: context.l10n.showQrCode,
          icon: const Icon(Icons.qr_code),
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => _NpubDialog(npub: _npub),
          ),
        ),
      ],
    ),
  );
}

class _NpubDialog extends StatefulWidget {
  final String npub;

  const _NpubDialog({required this.npub});

  @override
  State<_NpubDialog> createState() => _NpubDialogState();
}

class _NpubDialogState extends State<_NpubDialog> {
  var _copied = false;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.yourNpub),
    content: SizedBox(
      width: 320,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(context.l10n.npubDialogBody),
            const SizedBox(height: 16),
            // NIP-21, so that a phone camera opens a Nostr app
            Center(child: QrCodeView(data: 'nostr:${widget.npub}')),
            const SizedBox(height: 16),
            SecretBox(text: widget.npub),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.close),
      ),
      CopyButton(
        text: widget.npub,
        label: context.l10n.copyNpub,
        copied: _copied,
        onCopied: () => setState(() => _copied = true),
      ),
    ],
  );
}

class _DataKeyTile extends StatefulWidget {
  final String label;
  final DataKey dataKey;
  final String? kind;
  final String? nsec;
  final VoidCallback onReach;
  final VoidCallback onRotate;

  const _DataKeyTile({
    required this.label,
    required this.dataKey,
    required this.kind,
    required this.nsec,
    required this.onReach,
    required this.onRotate,
  });

  @override
  State<_DataKeyTile> createState() => _DataKeyTileState();
}

class _DataKeyTileState extends State<_DataKeyTile> {
  var _copied = false;

  String _where(AppLocalizations l10n) => switch (widget.kind) {
    'nsec' => l10n.keyHeldOnDevice,
    'nip55' => l10n.keyInSignerApp,
    'nip07' => l10n.keyInExtension,
    'nip46' => l10n.keyInBunker,
    _ => l10n.keyNotReachable,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    final reachable = widget.kind != null;
    final status = switch (widget.dataKey) {
      DataKey(isActive: true) => l10n.keyActive,
      DataKey(isRetiring: true) => l10n.keyRetiring,
      DataKey(:final status) => status ?? '',
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.label, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 2),
          Text(
            '$status. ${_where(l10n)}.',
            style: TextStyle(
              color: reachable ? scheme.onSurfaceVariant : scheme.error,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            children: [
              if (!reachable)
                TextButton(
                  onPressed: widget.onReach,
                  child: Text(l10n.addToThisDevice),
                ),
              if (widget.nsec != null)
                Semantics(
                  liveRegion: _copied,
                  child: TextButton.icon(
                    icon: Icon(_copied ? Icons.check : Icons.copy, size: 16),
                    label: Text(_copied ? l10n.copied : l10n.copyNsecBackup),
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: widget.nsec!),
                      );
                      if (mounted) setState(() => _copied = true);
                    },
                  ),
                ),
              if (reachable && widget.dataKey.isActive)
                TextButton(
                  onPressed: widget.onRotate,
                  child: Text(l10n.replace),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RelaysDialog extends StatefulWidget {
  final List<String> initial;

  const _RelaysDialog({required this.initial});

  @override
  State<_RelaysDialog> createState() => _RelaysDialogState();
}

class _RelaysDialogState extends State<_RelaysDialog> {
  late final _controller = TextEditingController(
    text: widget.initial.join('\n'),
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final relays = <String>[];
    for (final line in _controller.text.split('\n')) {
      final url = line.trim();
      if (url.isEmpty) continue;
      final uri = Uri.tryParse(url);
      if (uri == null ||
          !{'wss', 'ws'}.contains(uri.scheme) ||
          uri.host.isEmpty) {
        setState(() => _error = context.l10n.notARelayAddress(url));
        return;
      }
      relays.add(url);
    }
    if (relays.isEmpty) {
      setState(() => _error = context.l10n.keepOneRelay);
      return;
    }
    Navigator.of(context).pop(relays);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.dataRelays),
    content: SizedBox(
      width: 420,
      child: TextField(
        controller: _controller,
        minLines: 3,
        maxLines: 8,
        decoration: InputDecoration(
          labelText: context.l10n.relayAddresses,
          alignLabelWithHint: true,
          helperText: context.l10n.dataRelaysHelper,
          helperMaxLines: 2,
          errorText: _error,
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(onPressed: _save, child: Text(context.l10n.saveRelays)),
    ],
  );
}
