import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data_keys/data_key_list.dart';
import '../profiles.dart';
import '../services.dart';
import '../signers/signer_codec.dart';
import 'centered_scroll.dart';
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
          child: const Text('Cancel'),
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
      final signers = session.dataSigners!;
      final keys = session.list.keysOf(kDmScope).toList();
      return Scaffold(
        appBar: AppBar(title: const Text('Keys and relays')),
        body: CenteredScroll(
          maxWidth: 620,
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
          alignment: Alignment.topCenter,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const _Heading(
                axis: KeyAxis.identity,
                title: 'Identity',
                body:
                    'Signs the messages you send, opens the ones you '
                    'receive, and publishes your relay and key lists.',
              ),
              _IdentityTile(profiles: _profiles, pubkey: session.pubkey),
              const SizedBox(height: 28),
              const _Heading(
                axis: KeyAxis.data,
                title: 'Data keys',
                body:
                    'Keep the copy of what you sent, your drafts and what '
                    'you have read. Each active key holds a full copy.',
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
                    title: 'Add this key to this device',
                    body:
                        'Your list names ${shortNpub(key.pubkey)}. '
                        'Point iolite at the signer that holds it.',
                    expected: key,
                    onKey: (found) => session.reachDataKey(found.signer),
                  ),
                  onRotate: () => _addKey(
                    context,
                    title: 'Replace this key',
                    body:
                        'Your data moves to the new key, then the old key '
                        'asks the relays to forget it. Someone who already '
                        'has the old key keeps what they downloaded.',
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
                  label: const Text('Add a second key'),
                  onPressed: () => _addKey(
                    context,
                    title: 'Add a data key',
                    body:
                        'Every write then goes under both keys. If one is '
                        'lost or overwritten, the other copy remains.',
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
                        'Data relays',
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _editRelays(context),
                    child: const Text('Edit'),
                  ),
                ],
              ),
              const Text(
                'Where your data keys store their wraps. They see a pubkey '
                'with no visible link to your identity.',
              ),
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
            tooltip: _copied ? 'Copied' : 'Copy npub',
            icon: Icon(_copied ? Icons.check : Icons.copy),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: _npub));
              if (mounted) setState(() => _copied = true);
            },
          ),
        ),
        IconButton(
          tooltip: 'Show QR code',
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
    title: const Text('Your npub'),
    content: SizedBox(
      width: 320,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Whoever has it can write to you. Have them scan this, or '
              'send them the npub.',
            ),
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
        child: const Text('Close'),
      ),
      CopyButton(
        text: widget.npub,
        label: 'Copy npub',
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

  String get _where => switch (widget.kind) {
    'nsec' => 'Held on this device',
    'nip55' => 'In your signer app',
    'nip07' => 'In your browser extension',
    'nip46' => 'In a bunker',
    _ => 'Not reachable on this device',
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reachable = widget.kind != null;
    final status = switch (widget.dataKey) {
      DataKey(isActive: true) => 'Active',
      DataKey(isRetiring: true) => 'Being retired',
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
            '$status. $_where.',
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
                  child: const Text('Add to this device'),
                ),
              if (widget.nsec != null)
                Semantics(
                  liveRegion: _copied,
                  child: TextButton.icon(
                    icon: Icon(_copied ? Icons.check : Icons.copy, size: 16),
                    label: Text(_copied ? 'Copied' : 'Copy nsec to back it up'),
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
                  child: const Text('Replace'),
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
        setState(() => _error = '"$url" is not a relay address.');
        return;
      }
      relays.add(url);
    }
    if (relays.isEmpty) {
      setState(() => _error = 'Keep at least one relay.');
      return;
    }
    Navigator.of(context).pop(relays);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Data relays'),
    content: SizedBox(
      width: 420,
      child: TextField(
        controller: _controller,
        minLines: 3,
        maxLines: 8,
        decoration: InputDecoration(
          labelText: 'Relay addresses',
          alignLabelWithHint: true,
          helperText:
              'One per line. Data already stored stays on the old relays.',
          helperMaxLines: 2,
          errorText: _error,
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Save relays')),
    ],
  );
}
