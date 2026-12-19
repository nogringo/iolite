import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../config.dart';
import '../data_keys/data_key_list.dart';
import '../profiles.dart';
import '../relay_list_editor.dart';
import '../services.dart';
import '../signers/signer_codec.dart';
import 'centered_scroll.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'profile_widgets.dart';
import 'qr_code.dart';
import 'relays_dialog.dart';
import 'secret_box.dart';
import 'signer_form.dart';
import 'theme.dart';

/// Null for a signer that keeps its key elsewhere.
String? _nsecOf(NostrSigner? signer) =>
    switch (SignerCodec.privateKeyOf(signer)) {
      final String privateKey => Nsec(privateKey).encode(),
      null => null,
    };

/// Who signs what, and where the data lives.
class KeysScreen extends StatelessWidget {
  final Session session;

  const KeysScreen({super.key, required this.session});

  Profiles get _profiles => session.services.profiles;

  Future<bool> _answers(RelayUrl relay) async =>
      (await session.services.relayManager.connectRelay(relay)).connected;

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

  Widget _dataRelays(BuildContext context) {
    final l10n = context.l10n;
    final chat = session.chat;
    final notRead = session.relaysProblem?.detail;
    final relays = chat?.dataRelays ?? const <RelayUrl>[];
    final refusals = chat?.dataRelayRefusals ?? const {};
    return _RelaysSection(
      title: l10n.dataRelays,
      body: l10n.dataRelaysBody,
      relays: relays,
      refusals: {
        for (final MapEntry(key: relay, value: reason) in refusals.entries)
          relay: l10n.dataRelayRefuses(reason),
      },
      onEdit: notRead != null
          ? null
          : () => showRelaysDialog(
              context,
              title: l10n.dataRelays,
              helper: l10n.dataRelaysHelper,
              initial: relays,
              recommended: recommendedDataRelays,
              answers: _answers,
              onSave: session.setDataRelays,
            ),
      status: notRead != null
          ? _RelaysProblem(
              text: l10n.relayListNotRead(notRead),
              onRetry: session.refreshDataRelays,
            )
          : refusals.isNotEmpty
          ? _RelaysProblem(
              text: l10n.dataRelaysRefuseHelp,
              onRetry: chat!.retryDataRelays,
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([session, ?session.chat]),
    builder: (context, _) {
      final l10n = context.l10n;
      final chat = session.chat;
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
              if (_nsecOf(session.account) case final nsec?)
                Align(
                  alignment: Alignment.centerLeft,
                  child: _CopyTextButton(
                    text: nsec,
                    label: l10n.copyNsecBackup,
                  ),
                ),
              if (chat != null) ...[
                const SizedBox(height: 12),
                _RelaysSection(
                  title: l10n.messageRelays,
                  body: l10n.messageRelaysBody,
                  relays: chat.identityRelays,
                  onEdit: () => showRelaysDialog(
                    context,
                    title: l10n.messageRelays,
                    helper: l10n.messageRelaysHelper,
                    initial: chat.identityRelays,
                    answers: _answers,
                    onSave: chat.publishDmRelays,
                  ),
                ),
              ],
              if (session.relayList case final editor?) ...[
                const SizedBox(height: 20),
                _ProfileRelays(editor: editor, answers: _answers),
              ],
              const SizedBox(height: 28),
              _Heading(
                axis: KeyAxis.data,
                title: l10n.dataKeys,
                body: l10n.dataKeysRole,
              ),
              for (final key in keys)
                _DataKeyTile(
                  npub: Npub(key.pubkey).encode(),
                  dataKey: key,
                  kind: SignerCodec.kindOf(signers.signerOf(key.pubkey)),
                  nsec: _nsecOf(signers.signerOf(key.pubkey)),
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
              _dataRelays(context),
            ],
          ),
        ),
      );
    },
  );
}

/// What is wrong with a list of relays, and a way to ask them again.
class _RelaysProblem extends StatelessWidget {
  final String text;
  final VoidCallback onRetry;

  const _RelaysProblem({required this.text, required this.onRetry});

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      ErrorText(text),
      TextButton(onPressed: onRetry, child: Text(context.l10n.tryAgain)),
    ],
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

class _DataKeyTile extends StatelessWidget {
  final String npub;
  final DataKey dataKey;
  final String? kind;
  final String? nsec;
  final VoidCallback onReach;
  final VoidCallback onRotate;

  const _DataKeyTile({
    required this.npub,
    required this.dataKey,
    required this.kind,
    required this.nsec,
    required this.onReach,
    required this.onRotate,
  });

  String _where(AppLocalizations l10n) => switch (kind) {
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
    final reachable = kind != null;
    final status = switch (dataKey) {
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
          Text(
            shortNpub(dataKey.pubkey),
            style: Theme.of(context).textTheme.titleMedium,
          ),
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
                  onPressed: onReach,
                  child: Text(l10n.addToThisDevice),
                ),
              _CopyTextButton(text: npub, label: l10n.copyNpub),
              if (nsec case final nsec?)
                _CopyTextButton(text: nsec, label: l10n.copyNsecBackup),
              if (reachable && dataKey.isActive)
                TextButton(onPressed: onRotate, child: Text(l10n.replace)),
            ],
          ),
        ],
      ),
    );
  }
}

class _CopyTextButton extends StatefulWidget {
  final String text;
  final String label;

  const _CopyTextButton({required this.text, required this.label});

  @override
  State<_CopyTextButton> createState() => _CopyTextButtonState();
}

class _CopyTextButtonState extends State<_CopyTextButton> {
  var _copied = false;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: _copied,
    child: TextButton.icon(
      icon: Icon(_copied ? Icons.check : Icons.copy, size: 16),
      label: Text(_copied ? context.l10n.copied : widget.label),
      onPressed: () async {
        await Clipboard.setData(ClipboardData(text: widget.text));
        if (mounted) setState(() => _copied = true);
      },
    ),
  );
}

/// A list of relays under its title, with what they are for.
class _RelaysSection extends StatelessWidget {
  final String title;
  final String body;
  final List<String> relays;

  /// What is wrong with some of [relays].
  final Map<String, String> refusals;

  /// Null while the list can't be edited.
  final VoidCallback? onEdit;

  /// Shown under the relays, such as why they were not read.
  final Widget? status;

  const _RelaysSection({
    required this.title,
    required this.body,
    required this.relays,
    required this.onEdit,
    this.refusals = const {},
    this.status,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ),
            TextButton(
              onPressed: onEdit,
              // the screen has one of these per list
              child: Text(l10n.edit, semanticsLabel: '${l10n.edit}, $title'),
            ),
          ],
        ),
        Text(body),
        const SizedBox(height: 8),
        for (final relay in relays)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(relay),
                if (refusals[relay] case final refusal?) ErrorText(refusal),
              ],
            ),
          ),
        ?status,
      ],
    );
  }
}

/// The relay list of the identity (kind 10002), asked from the relays when
/// the screen opens: an edit rewrites what they hold.
class _ProfileRelays extends StatefulWidget {
  final RelayListEditor editor;
  final Future<bool> Function(RelayUrl relay) answers;

  const _ProfileRelays({required this.editor, required this.answers});

  @override
  State<_ProfileRelays> createState() => _ProfileRelaysState();
}

class _ProfileRelaysState extends State<_ProfileRelays> {
  Nip01Event? _current;
  var _loading = true;

  /// Why the list was not read. Nothing is saved then.
  String? _notRead;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _notRead = null;
    });
    try {
      final current = await widget.editor.read();
      if (!mounted) return;
      _current = current;
    } on RelayListNotReadException catch (e) {
      _notRead = e.reason;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save(List<String> relays) async {
    final saved = await widget.editor.save(current: _current, relays: relays);
    if (mounted) setState(() => _current = saved);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final current = _current;
    final relays = current == null ? const <RelayUrl>[] : allRelaysOf(current);
    final notRead = _notRead;
    return _RelaysSection(
      title: l10n.profileRelays,
      body: l10n.profileRelaysBody,
      relays: relays,
      onEdit: _loading || notRead != null
          ? null
          : () => showRelaysDialog(
              context,
              title: l10n.profileRelays,
              helper: l10n.profileRelaysHelper,
              initial: relays,
              answers: widget.answers,
              onSave: _save,
            ),
      status: _loading
          ? LinearProgressIndicator(semanticsLabel: l10n.loading)
          : notRead == null
          ? null
          : _RelaysProblem(
              text: l10n.relayListNotRead(notRead),
              onRetry: _load,
            ),
    );
  }
}
