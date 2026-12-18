import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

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
import 'secret_box.dart';
import 'signer_form.dart';
import 'theme.dart';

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
              if (chat != null) ...[
                const SizedBox(height: 12),
                _RelaysSection(
                  title: l10n.messageRelays,
                  body: l10n.messageRelaysBody,
                  relays: chat.identityRelays,
                  onEdit: () => _showRelaysDialog(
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
              _RelaysSection(
                title: l10n.dataRelays,
                body: l10n.dataRelaysBody,
                relays: chat?.dataRelays ?? const [],
                onEdit: () => _showRelaysDialog(
                  context,
                  title: l10n.dataRelays,
                  helper: l10n.dataRelaysHelper,
                  initial: session.list.relays,
                  answers: _answers,
                  onSave: session.setDataRelays,
                ),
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

/// A list of relays under its title, with what they are for.
class _RelaysSection extends StatelessWidget {
  final String title;
  final String body;
  final List<String> relays;

  /// Null while the list can't be edited.
  final VoidCallback? onEdit;

  /// Shown under the relays, such as why they were not read.
  final Widget? status;

  const _RelaysSection({
    required this.title,
    required this.body,
    required this.relays,
    required this.onEdit,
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
            child: Text(relay),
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
          : () => _showRelaysDialog(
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
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ErrorText(l10n.relayListNotRead(notRead)),
                TextButton(onPressed: _load, child: Text(l10n.tryAgain)),
              ],
            ),
    );
  }
}

/// Has the user add relays to [initial] and remove some, and closes once
/// [onSave] took the new list. What it throws is shown, and the dialog stays
/// open.
///
/// A relay the list gains is put to [answers] at once: one that does not
/// answer says so on its row, and is saved only once the user saw that.
Future<void> _showRelaysDialog(
  BuildContext context, {
  required String title,
  required String helper,
  required List<String> initial,
  required Future<bool> Function(RelayUrl relay) answers,
  required Future<void> Function(List<String> relays) onSave,
}) => showDialog<void>(
  context: context,
  builder: (_) => _RelaysDialog(
    title: title,
    helper: helper,
    initial: initial,
    answers: answers,
    onSave: onSave,
  ),
);

class _RelaysDialog extends StatefulWidget {
  final String title;
  final String helper;
  final List<String> initial;
  final Future<bool> Function(RelayUrl relay) answers;
  final Future<void> Function(List<String> relays) onSave;

  const _RelaysDialog({
    required this.title,
    required this.helper,
    required this.initial,
    required this.answers,
    required this.onSave,
  });

  @override
  State<_RelaysDialog> createState() => _RelaysDialogState();
}

class _RelaysDialogState extends State<_RelaysDialog> {
  static final _separators = RegExp(r'[\s,]+');

  late final _initial = widget.initial
      .map(RelayUrl.tryParse)
      .nonNulls
      .toSet()
      .toList();
  late final _relays = [..._initial];
  final _typed = TextEditingController();

  /// What was typed that is not a relay address. It stays in the field.
  var _notRelays = const <String>[];

  /// The relays being asked whether they answer.
  final _asked = <RelayUrl, Future<void>>{};
  final _silent = <RelayUrl>{};
  var _busy = false;
  String? _failure;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  Future<void> _ask(RelayUrl relay) async {
    final answers = await widget.answers(relay);
    _asked.remove(relay);
    if (!mounted) return;
    setState(() {
      if (!answers && _relays.contains(relay)) _silent.add(relay);
    });
  }

  /// Moves the addresses in the field to the list, and says whether the field
  /// held nothing else.
  bool _addTyped() {
    final added = <RelayUrl>[];
    final notRelays = <String>[];
    for (final input in _typed.text.split(_separators)) {
      if (input.isEmpty) continue;
      final relay = RelayUrl.fromUserInput(input);
      relay == null ? notRelays.add(input) : added.add(relay);
    }
    final rest = notRelays.join(' ');
    setState(() {
      for (final relay in added) {
        if (_relays.contains(relay)) continue;
        _relays.add(relay);
        if (!_initial.contains(relay)) _asked[relay] ??= _ask(relay);
      }
      _notRelays = notRelays;
      _typed.value = TextEditingValue(
        text: rest,
        selection: TextSelection.collapsed(offset: rest.length),
      );
    });
    return notRelays.isEmpty;
  }

  void _onTyped(String text) {
    // a pasted list, or Enter where it breaks the line
    if (text.contains('\n')) {
      _addTyped();
    } else {
      setState(() => _notRelays = const []);
    }
  }

  void _remove(RelayUrl relay) => setState(() {
    _relays.remove(relay);
    _silent.remove(relay);
  });

  Future<void> _save() async {
    final l10n = context.l10n;
    // what was typed and not added yet is meant to be saved too
    if (!_addTyped() || _relays.isEmpty) return;
    final seen = {..._silent};
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await Future.wait(_asked.values);
      if (!mounted) return;
      if (_silent.any((relay) => !seen.contains(relay))) {
        setState(() => _busy = false);
        return;
      }
      await widget.onSave(_relays);
      if (mounted) Navigator.of(context).pop();
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failure = l10n.notSaved('$e');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final typed = _typed.text.trim().isNotEmpty;
    final changed = typed || !listEquals(_relays, _initial);
    return AlertDialog(
      title: Text(widget.title),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.helper),
            const SizedBox(height: 8),
            if (_relays.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  _initial.isEmpty ? l10n.giveOneRelay : l10n.keepOneRelay,
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            for (final relay in _relays)
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(relay),
                        if (_silent.contains(relay))
                          DefaultTextStyle.merge(
                            style: theme.textTheme.bodySmall,
                            child: ErrorText(l10n.relayNotAnswering),
                          ),
                      ],
                    ),
                  ),
                  if (_asked.containsKey(relay))
                    SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        semanticsLabel: l10n.working,
                      ),
                    ),
                  IconButton(
                    tooltip: l10n.removeRelay(relay),
                    icon: const Icon(Icons.close),
                    onPressed: _busy ? null : () => _remove(relay),
                  ),
                ],
              ),
            const SizedBox(height: 12),
            TextField(
              controller: _typed,
              enabled: !_busy,
              // not one line, which would glue the lines of a pasted list
              minLines: 1,
              maxLines: 4,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: _onTyped,
              // in place of the default, which would leave the field
              onEditingComplete: _addTyped,
              decoration: InputDecoration(
                labelText: l10n.addRelay,
                hintText: 'wss://',
                errorMaxLines: 3,
                errorText: switch (_notRelays) {
                  [] => null,
                  [final input] => l10n.notARelayAddress(input),
                  _ => l10n.notRelayAddresses(
                    _notRelays.map((input) => '"$input"').join(', '),
                  ),
                },
                suffixIcon: IconButton(
                  tooltip: l10n.addRelay,
                  icon: const Icon(Icons.add),
                  onPressed: _busy ? null : _addTyped,
                ),
              ),
            ),
            if (_failure case final failure?) ...[
              const SizedBox(height: 12),
              ErrorText(failure),
            ],
            if (_busy) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(semanticsLabel: l10n.working),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _busy || !changed || (_relays.isEmpty && !typed)
              ? null
              : _save,
          child: Text(_silent.isEmpty ? l10n.saveRelays : l10n.saveAnyway),
        ),
      ],
    );
  }
}
