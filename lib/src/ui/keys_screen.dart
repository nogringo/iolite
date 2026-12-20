import 'dart:async';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../config.dart';
import '../data_keys/data_key_list.dart';
import '../inbox_servers.dart';
import '../message_relay_checks.dart';
import '../profiles.dart';
import '../relay_list_editor.dart';
import '../services.dart';
import '../signers/signer_codec.dart';
import 'backup_dialog.dart';
import 'centered_scroll.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'npub_dialog.dart';
import 'profile_widgets.dart';
import 'relay_note.dart';
import 'relays_dialog.dart';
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
      contentPadding: const EdgeInsets.fromLTRB(
        24 - SignerForm.gutter,
        16,
        24 - SignerForm.gutter,
        24,
      ),
      content: SizedBox(
        width: 440 + 2 * SignerForm.gutter,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(padding: SignerForm.inset, child: Text(body)),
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
      notes: {
        for (final MapEntry(key: relay, value: reason) in refusals.entries)
          relay: (
            level: RelayNoteLevel.problem,
            text: l10n.dataRelayRefuses(reason),
          ),
      },
      onEdit: notRead != null
          ? null
          : () => showRelaysDialog(
              context,
              title: l10n.dataRelays,
              helper: l10n.dataRelaysHelper,
              initial: relays,
              recommended: recommendedDataRelays,
              check: (relay) =>
                  noteIfSilent(session.services.relayManager, relay, l10n),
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
              if (nsecOf(session.account) case final nsec?) ...[
                const SizedBox(height: 8),
                Text(l10n.nsecSaferElsewhere),
                Wrap(
                  children: [
                    TextButton.icon(
                      icon: const Icon(Icons.key, size: 16),
                      label: Text(l10n.backUpAccount),
                      onPressed: () => showBackupDialog(context, session),
                    ),
                    _CopyTextButton(text: nsec, label: l10n.copyNsec),
                  ],
                ),
              ],
              if (chat != null) ...[
                const SizedBox(height: 12),
                _MessageRelays(chat: chat, checks: session.messageRelayChecks),
              ],
              if (session.inboxServers case final editor?)
                _InboxServers(editor: editor),
              if (session.relayList case final editor?) ...[
                const SizedBox(height: 20),
                _ProfileRelays(
                  editor: editor,
                  relayManager: session.services.relayManager,
                ),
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
                  nsec: nsecOf(signers.signerOf(key.pubkey)),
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
          onPressed: () => showNpubDialog(context, widget.pubkey),
        ),
      ],
    ),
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
  final List<RelayUrl> relays;

  /// What there is to know about some of [relays].
  final Map<RelayUrl, RelayNote> notes;

  /// Null while the list can't be edited.
  final VoidCallback? onEdit;

  /// Shown under the relays, such as why they were not read.
  final Widget? status;

  const _RelaysSection({
    required this.title,
    required this.body,
    required this.relays,
    required this.onEdit,
    this.notes = const {},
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
                if (notes[relay] case final note?) RelayNoteText(note),
              ],
            ),
          ),
        ?status,
      ],
    );
  }
}

/// Where the identity receives its messages (kind 10050), each relay checked
/// when the screen opens.
class _MessageRelays extends StatefulWidget {
  final ChatService chat;
  final MessageRelayChecks checks;

  const _MessageRelays({required this.chat, required this.checks});

  @override
  State<_MessageRelays> createState() => _MessageRelaysState();
}

class _MessageRelaysState extends State<_MessageRelays> {
  /// What the check of each relay found, null while it runs.
  final _found = <RelayUrl, MessageRelayCheck?>{};

  ChatService get _chat => widget.chat;

  @override
  void initState() {
    super.initState();
    _checkNew();
  }

  @override
  void didUpdateWidget(_MessageRelays oldWidget) {
    super.didUpdateWidget(oldWidget);
    _checkNew();
  }

  void _checkNew() {
    for (final relay in _chat.identityRelays) {
      if (_found.containsKey(relay)) continue;
      _found[relay] = null;
      unawaited(_check(relay));
    }
  }

  Future<void> _check(RelayUrl relay) async {
    final found = await widget.checks.check(relay);
    if (mounted) setState(() => _found[relay] = found);
  }

  void _retry() {
    widget.checks.forget();
    _chat.retryMessageRelays();
    setState(() {
      _found.clear();
      _checkNew();
    });
  }

  RelayNote? _noteOf(RelayUrl relay, AppLocalizations l10n) {
    if (_chat.messageRelayRefusals[relay] case final reason?) {
      return (
        level: RelayNoteLevel.problem,
        text: l10n.messageRelayRefuses(reason),
      );
    }
    return switch (_found[relay]) {
      null => null,
      (verdict: MessageRelayVerdict.membersOnly, detail: _)
          when _chat.servesIdentity(relay) =>
        messageRelayNote(l10n, (
          verdict: MessageRelayVerdict.protects,
          detail: '',
        )),
      final found => messageRelayNote(l10n, found),
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final relays = _chat.identityRelays;
    final notes = {for (final relay in relays) relay: ?_noteOf(relay, l10n)};
    return _RelaysSection(
      title: l10n.messageRelays,
      body: l10n.messageRelaysBody,
      relays: relays,
      notes: notes,
      onEdit: () => showRelaysDialog(
        context,
        title: l10n.messageRelays,
        helper: l10n.messageRelaysHelper,
        initial: relays,
        recommended: const [if (inboxRelay != '') inboxRelay],
        check: (relay) async =>
            messageRelayNote(l10n, await widget.checks.check(relay)),
        onSave: _chat.publishDmRelays,
      ),
      status: relays.any((relay) => _found[relay] == null)
          ? LinearProgressIndicator(semanticsLabel: l10n.checkingRelays)
          : notes.values.any((note) => note.level == RelayNoteLevel.problem)
          ? _RelaysProblem(text: l10n.messageRelaysHelp, onRetry: _retry)
          : null,
    );
  }
}

/// The relay list of the identity (kind 10002), asked from the relays when
/// the screen opens: an edit rewrites what they hold.
class _ProfileRelays extends StatefulWidget {
  final RelayListEditor editor;
  final RelayManager relayManager;

  const _ProfileRelays({required this.editor, required this.relayManager});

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
              check: (relay) => noteIfSilent(widget.relayManager, relay, l10n),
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

/// Where the identity receives the files sent to it (kind 11708), read when
/// the screen opens. Shown once there is a server to offer or to take off.
class _InboxServers extends StatefulWidget {
  final InboxServersEditor editor;

  const _InboxServers({required this.editor});

  @override
  State<_InboxServers> createState() => _InboxServersState();
}

class _InboxServersState extends State<_InboxServers> {
  Nip01Event? _current;
  var _loading = true;
  var _saving = false;

  /// Why the list was not read. Nothing is saved then.
  String? _notRead;
  String? _failure;

  /// It stays once it showed a server, which the user may have taken off.
  var _isShown = false;

  static final _offered = fileServer == '' ? null : Uri.parse(fileServer);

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
    } on InboxServersNotReadException catch (e) {
      _notRead = e.reason;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save(List<String> servers) async {
    final l10n = context.l10n;
    setState(() {
      _saving = true;
      _failure = null;
    });
    try {
      final saved = await widget.editor.save(
        current: _current,
        servers: servers,
      );
      if (mounted) _current = saved;
    } on SignerRequestException catch (e) {
      _failure = l10n.signerDidNotAnswer('$e');
    }
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final servers = inboxServersIn(_current);
    final offered = _offered;
    final canOffer =
        offered != null && !servers.contains(offered.origin) && !_loading;
    _isShown |= servers.isNotEmpty || offered != null;
    if (!_isShown) return const SizedBox.shrink();
    final notRead = _notRead;
    final canEdit = !_loading && !_saving && notRead == null;
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              l10n.inboxServers,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          Text(l10n.inboxServersBody),
          const SizedBox(height: 8),
          if (_loading)
            LinearProgressIndicator(semanticsLabel: l10n.loading)
          else if (notRead != null)
            _RelaysProblem(
              text: l10n.inboxServersNotRead(notRead),
              onRetry: _load,
            )
          else if (servers.isEmpty)
            Text(l10n.inboxServersNone),
          for (final server in servers)
            Row(
              children: [
                Expanded(child: Text(server)),
                IconButton(
                  tooltip: l10n.removeRelay(server),
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: canEdit
                      ? () => _save([...servers]..remove(server))
                      : null,
                ),
              ],
            ),
          if (canOffer && notRead == null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.add, size: 18),
                label: Text(l10n.receiveFilesOn(offered.host)),
                onPressed: canEdit
                    ? () => _save([...servers, offered.origin])
                    : null,
              ),
            ),
          if (_failure case final failure?) ErrorText(failure),
        ],
      ),
    );
  }
}
