import 'dart:async';

import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../config.dart';
import '../data_keys/data_key_list.dart';
import '../message_relay_checks.dart';
import '../profiles.dart';
import '../publish_refusals.dart';
import '../relay_list_editor.dart';
import '../server_list_editor.dart';
import '../services.dart';
import '../signers/signer_codec.dart';
import 'backup_dialog.dart';
import 'centered_scroll.dart';
import 'file_servers_dialog.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'move_to_signer_dialog.dart';
import 'npub_dialog.dart';
import 'pending_requests.dart';
import 'profile_widgets.dart';
import 'relay_note.dart';
import 'relay_tile.dart';
import 'relays_dialog.dart';
import 'signer_form.dart';
import 'theme.dart';

/// Who signs what, and where the data lives.
class KeysScreen extends StatelessWidget {
  final Session session;

  const KeysScreen({super.key, required this.session});

  static const _maxWidth = 620.0;
  static const _gutter = 20.0;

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

  Widget _dataRelays(BuildContext context, List<DataKey> keys) {
    final l10n = context.l10n;
    final chat = session.chat;
    final notRead = session.relaysProblem?.detail;
    final relays = chat?.dataRelays ?? const <RelayUrl>[];
    final messageRelays = chat?.identityRelays ?? const <RelayUrl>[];
    final refusals = chat?.dataRelayRefusals ?? const {};
    final active = [
      for (final key in keys)
        if (key.isActive) key,
    ];
    Future<void> edit({RelayUrl? replacing}) => showRelaysDialog(
      context,
      services: session.services,
      title: l10n.dataRelays,
      helper: l10n.dataRelaysHelper,
      initial: relays,
      offered: {
        l10n.recommendedRelays: apartFrom(messageRelays, recommendedDataRelays),
      },
      folded: {l10n.otherDataRelays: apartFrom(messageRelays, otherDataRelays)},
      replacing: replacing,
      check: (relay) =>
          noteIfSilent(session.services.relayManager, relay, l10n),
      onSave: session.setDataRelays,
    );
    return _RelaysSection(
      services: session.services,
      title: l10n.dataRelays,
      body: l10n.dataRelaysBody,
      relays: relays,
      notes: {
        for (final MapEntry(key: relay, value: reason) in refusals.entries)
          relay: (
            level: RelayNoteLevel.problem,
            text: noteWithDetail(l10n, l10n.dataRelayRefuses, reason),
          ),
      },
      onEdit: notRead != null ? null : edit,
      fixOf: notRead != null || chat == null
          ? null
          : (relay) => _RelayFix(
              relay: relay,
              help: l10n.dataRelaysRefuseHelp,
              npub: active.length == 1
                  ? Npub(active.single.pubkey).encode()
                  : null,
              onRetry: chat.retryDataRelays,
              onReplace: () => edit(replacing: relay),
            ),
      status: notRead != null
          ? _RelaysProblem(
              text: l10n.relayListNotRead(notRead),
              onRetry: session.refreshDataRelays,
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
      final identityNsec = nsecOf(session.account);
      return Scaffold(
        appBar: ColumnAppBar(
          title: Text(l10n.keysAndServers),
          maxWidth: _maxWidth,
          gutter: _gutter,
        ),
        body: BelowRequests(
          child: CenteredScroll(
            maxWidth: _maxWidth,
            padding: const EdgeInsets.fromLTRB(_gutter, 8, _gutter, 40),
            alignment: Alignment.topCenter,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Heading(
                  axis: KeyAxis.identity,
                  title: l10n.identity,
                  body: l10n.identityRole,
                ),
                _KeyCard(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    0,
                    8,
                    identityNsec == null ? 0 : 8,
                  ),
                  children: [
                    _IdentityTile(profiles: _profiles, pubkey: session.pubkey),
                    if (identityNsec != null)
                      _BackupActions(
                        due: session.backupDue,
                        label: l10n.backUpAccount,
                        onBackUp: () => showBackupDialog(context, session),
                        others: [
                          TextButton(
                            onPressed: () =>
                                showMoveToSignerDialog(context, identityNsec),
                            child: Text(l10n.moveToSigner),
                          ),
                        ],
                      ),
                  ],
                ),
                if (chat != null) ...[
                  const SizedBox(height: 12),
                  _MessageRelays(
                    services: session.services,
                    chat: chat,
                    checks: session.messageRelayChecks,
                    npub: Npub(session.pubkey).encode(),
                  ),
                ],
                if (session.inboxServers case final editor?)
                  _InboxServers(editor: editor),
                if (session.blossomServers case final editor?) ...[
                  const SizedBox(height: 20),
                  _BlossomServers(editor: editor),
                ],
                if (session.relayList case final editor?) ...[
                  const SizedBox(height: 20),
                  _ProfileRelays(
                    editor: editor,
                    services: session.services,
                    dataRelays: chat?.dataRelays ?? const [],
                  ),
                ],
                const SizedBox(height: 40),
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
                    backupDue: session.backupDue,
                    // the backup of the account holds it already
                    onBackUp:
                        identityNsec == null &&
                            nsecOf(signers.signerOf(key.pubkey)) != null
                        ? () => showBackupDialog(context, session)
                        : null,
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
                _Actions([
                  TextButton.icon(
                    icon: const Icon(Icons.add, size: 18),
                    label: Text(l10n.addDataKey),
                    onPressed: () => _addKey(
                      context,
                      title: l10n.addDataKey,
                      body: l10n.addDataKeyBody,
                      onKey: (key) =>
                          session.addDataKey(key.signer, bunker: key.bunker),
                    ),
                  ),
                ]),
                const SizedBox(height: 20),
                _dataRelays(context, keys),
              ],
            ),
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
      _Actions([
        TextButton(onPressed: onRetry, child: Text(context.l10n.tryAgain)),
      ]),
    ],
  );
}

/// What the user can do about a relay that does not do its job.
class _RelayFix extends StatelessWidget {
  final RelayUrl relay;
  final String help;

  /// What the relay should let in, if there is one.
  final String? npub;
  final VoidCallback onRetry;
  final VoidCallback onReplace;

  const _RelayFix({
    required this.relay,
    required this.help,
    required this.npub,
    required this.onRetry,
    required this.onReplace,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(
            start: RelayNoteText.textIndent,
            top: 2,
          ),
          child: Text(
            help,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        _Actions([
          if (npub case final npub?)
            _CopyTextButton(text: npub, label: l10n.copyNpub),
          TextButton(onPressed: onRetry, child: Text(l10n.tryAgain)),
          TextButton(
            onPressed: onReplace,
            child: Text(
              l10n.replace,
              semanticsLabel: '${l10n.replace}, ${shownRelay(relay)}',
            ),
          ),
        ]),
      ],
    );
  }
}

/// Buttons whose first label lines up with the text above them, or the last
/// one with the end of the column when [atEnd].
class _Actions extends StatelessWidget {
  final List<Widget> children;
  final bool atEnd;

  const _Actions(this.children, {this.atEnd = false});

  /// What a text button keeps before its label.
  static const _padding = 12.0;

  @override
  Widget build(BuildContext context) => Transform.translate(
    offset: Offset(
      atEnd == (Directionality.of(context) == TextDirection.ltr)
          ? _padding
          : -_padding,
      0,
    ),
    child: Wrap(children: children),
  );
}

/// The backup of a key that iolite holds, which stands out as long as it is
/// [due].
class _BackupActions extends StatelessWidget {
  final bool due;
  final String label;
  final VoidCallback onBackUp;
  final List<Widget> others;

  const _BackupActions({
    required this.due,
    required this.label,
    required this.onBackUp,
    required this.others,
  });

  @override
  Widget build(BuildContext context) {
    const icon = Icon(Icons.key, size: 16);
    if (!due) {
      return _Actions([
        TextButton.icon(icon: icon, label: Text(label), onPressed: onBackUp),
        ...others,
      ]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.warning_amber,
              size: 18,
              color: Theme.of(context).colorScheme.error,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(context.l10n.notBackedUpYet)),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 4,
          children: [
            FilledButton.icon(
              icon: icon,
              label: Text(label),
              onPressed: onBackUp,
            ),
            ...others,
          ],
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// A key, what it is and what can be done with it.
class _KeyCard extends StatelessWidget {
  final EdgeInsets padding;
  final List<Widget> children;

  const _KeyCard({
    this.padding = const EdgeInsets.fromLTRB(16, 12, 8, 8),
    required this.children,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    ),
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
            child: Text(
              title,
              // between the title of the screen and those of the lists
              style: Theme.of(context).textTheme.titleLarge
                  ?.copyWith(fontSize: 19),
            ),
          ),
        ],
      ),
      const SizedBox(height: 6),
      _Description(body),
      const SizedBox(height: 8),
    ],
  );
}

/// What a part of the screen is for, quieter than what it holds.
class _Description extends StatelessWidget {
  final String text;

  const _Description(this.text);

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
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
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.profiles,
    builder: (context, _) => FutureBuilder(
      future: widget.profiles.of(widget.pubkey),
      builder: (context, snapshot) {
        final name = snapshot.data?.name;
        final npub = shortNpub(widget.pubkey);
        return ListTile(
          contentPadding: EdgeInsets.zero,
          // as tall without a name, which leaves out the second line
          minTileHeight: 72,
          leading: Avatar(profiles: widget.profiles, pubkey: widget.pubkey),
          title: Text(
            name ?? npub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: name == null ? null : Text(npub),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                liveRegion: _copied,
                child: IconButton(
                  tooltip: _copied
                      ? context.l10n.copied
                      : context.l10n.copyNpub,
                  icon: Icon(_copied ? Icons.check : Icons.copy, size: 20),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: _npub));
                    if (mounted) setState(() => _copied = true);
                  },
                ),
              ),
              IconButton(
                tooltip: context.l10n.showQrCode,
                icon: const Icon(Icons.qr_code, size: 20),
                onPressed: () => showNpubDialog(context, widget.pubkey),
              ),
            ],
          ),
        );
      },
    ),
  );
}

class _DataKeyTile extends StatelessWidget {
  final String npub;
  final DataKey dataKey;
  final String? kind;

  final bool backupDue;

  /// Null when there is nothing for the user to back up here.
  final VoidCallback? onBackUp;
  final VoidCallback onReach;
  final VoidCallback onRotate;

  const _DataKeyTile({
    required this.npub,
    required this.dataKey,
    required this.kind,
    required this.backupDue,
    required this.onBackUp,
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
    final copyNpub = _CopyTextButton(text: npub, label: l10n.copyNpub);
    final status = switch (dataKey) {
      DataKey(isActive: true) => l10n.keyActive,
      DataKey(isRetiring: true) => l10n.keyRetiring,
      DataKey(:final status) => status ?? '',
    };
    return _KeyCard(
      children: [
        Row(
          children: [
            const KeyMark(KeyAxis.data),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                shortNpub(dataKey.pubkey),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (reachable && dataKey.isActive)
              TextButton(onPressed: onRotate, child: Text(l10n.replaceKey)),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          '$status. ${_where(l10n)}.',
          style: TextStyle(
            color: reachable ? scheme.onSurfaceVariant : scheme.error,
          ),
        ),
        const SizedBox(height: 4),
        if (onBackUp case final onBackUp?)
          _BackupActions(
            due: backupDue,
            label: l10n.backUpDataKey,
            onBackUp: onBackUp,
            others: [copyNpub],
          )
        else
          _Actions([
            if (!reachable)
              TextButton(onPressed: onReach, child: Text(l10n.addToThisDevice)),
            copyNpub,
          ]),
      ],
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

/// The title of a list, with the button that edits it.
class _EditableTitle extends StatelessWidget {
  final String title;

  /// Null while the list can't be edited.
  final VoidCallback? onEdit;

  const _EditableTitle({required this.title, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
        ),
        _Actions([
          TextButton(
            // no least width: a short label would sit in the middle of it
            style: TextButton.styleFrom(minimumSize: const Size(0, 40)),
            onPressed: onEdit,
            // the screen has one of these per list
            child: Text(l10n.edit, semanticsLabel: '${l10n.edit}, $title'),
          ),
        ], atEnd: true),
      ],
    );
  }
}

/// A list of relays under its title, with what they are for.
class _RelaysSection extends StatelessWidget {
  final Services services;
  final String title;
  final String body;
  final List<RelayUrl> relays;

  /// What there is to know about some of [relays].
  final Map<RelayUrl, RelayNote> notes;

  /// Null while the list can't be edited.
  final VoidCallback? onEdit;

  /// What the user can do about a relay whose note is a problem.
  final Widget Function(RelayUrl relay)? fixOf;

  /// Shown under the relays, such as why they were not read.
  final Widget? status;

  const _RelaysSection({
    required this.services,
    required this.title,
    required this.body,
    required this.relays,
    required this.onEdit,
    this.notes = const {},
    this.fixOf,
    this.status,
  });

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _EditableTitle(title: title, onEdit: onEdit),
      _Description(body),
      const SizedBox(height: 8),
      for (final relay in relays)
        RelayTile(
          services: services,
          relay: relay,
          detailed: false,
          children: [
            if (notes[relay] case final note?) ...[
              RelayNoteText(note),
              if (note.level == RelayNoteLevel.problem) ?fixOf?.call(relay),
            ],
          ],
        ),
      ?status,
    ],
  );
}

/// Where the identity receives its messages (kind 10050), each relay checked
/// when the screen opens.
class _MessageRelays extends StatefulWidget {
  final Services services;
  final ChatService chat;
  final MessageRelayChecks checks;

  /// Of the identity, which a relay for its members should let in.
  final String npub;

  const _MessageRelays({
    required this.services,
    required this.chat,
    required this.checks,
    required this.npub,
  });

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
        text: noteWithDetail(l10n, l10n.messageRelayRefuses, reason),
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
    Future<void> edit({RelayUrl? replacing}) => showRelaysDialog(
      context,
      services: widget.services,
      title: l10n.messageRelays,
      helper: l10n.messageRelaysHelper,
      initial: relays,
      offered: {
        l10n.recommendedRelays: apartFrom(
          _chat.dataRelays,
          defaultMessageRelays,
        ),
      },
      folded: {
        l10n.otherMessageRelays: apartFrom(
          _chat.dataRelays,
          otherMessageRelays,
        ),
      },
      replacing: replacing,
      check: (relay) async =>
          messageRelayNote(l10n, await widget.checks.check(relay)),
      onSave: _chat.publishDmRelays,
    );
    return _RelaysSection(
      services: widget.services,
      title: l10n.messageRelays,
      body: l10n.messageRelaysBody,
      relays: relays,
      notes: notes,
      onEdit: edit,
      fixOf: (relay) => _RelayFix(
        relay: relay,
        help: l10n.identityRelayHelp,
        npub: widget.npub,
        onRetry: _retry,
        onReplace: () => edit(replacing: relay),
      ),
      status: relays.any((relay) => _found[relay] == null)
          ? LinearProgressIndicator(semanticsLabel: l10n.checkingRelays)
          : null,
    );
  }
}

/// The relay list of the identity (kind 10002), asked from the relays when
/// the screen opens: an edit rewrites what they hold.
class _ProfileRelays extends StatefulWidget {
  final RelayListEditor editor;
  final Services services;
  final List<RelayUrl> dataRelays;

  const _ProfileRelays({
    required this.editor,
    required this.services,
    required this.dataRelays,
  });

  @override
  State<_ProfileRelays> createState() => _ProfileRelaysState();
}

class _ProfileRelaysState extends State<_ProfileRelays> {
  late final _refusals = ProfileRefusals(
    queue: widget.editor.queue,
    identity: widget.editor.me,
  );
  Nip01Event? _current;
  var _loading = true;

  /// Why the list was not read. Nothing is saved then.
  String? _notRead;

  @override
  void initState() {
    super.initState();
    _load();
    unawaited(_refusals.open());
  }

  @override
  void dispose() {
    _refusals.dispose();
    super.dispose();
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
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _refusals,
    builder: (context, _) {
      final l10n = context.l10n;
      final current = _current;
      final relays = current == null
          ? const <RelayUrl>[]
          : allRelaysOf(current);
      final notRead = _notRead;
      final canEdit = !_loading && notRead == null;
      Future<void> edit({RelayUrl? replacing}) => showRelaysDialog(
        context,
        services: widget.services,
        title: l10n.profileRelays,
        helper: l10n.profileRelaysHelper,
        initial: relays,
        offered: {
          l10n.recommendedRelays: apartFrom(widget.dataRelays, fallbackRelays),
        },
        replacing: replacing,
        check: (relay) =>
            noteIfSilent(widget.services.relayManager, relay, l10n),
        onSave: _save,
      );
      return _RelaysSection(
        services: widget.services,
        title: l10n.profileRelays,
        body: l10n.profileRelaysBody,
        relays: relays,
        notes: {
          for (final relay in relays)
            if (_refusals.refusalOf(relay) case final reason?)
              relay: (
                level: RelayNoteLevel.problem,
                text: noteWithDetail(l10n, l10n.profileRelayRefuses, reason),
              ),
        },
        onEdit: canEdit ? edit : null,
        fixOf: canEdit
            ? (relay) => _RelayFix(
                relay: relay,
                help: l10n.identityRelayHelp,
                npub: Npub(widget.editor.me).encode(),
                onRetry: () => _refusals.retry(relay),
                onReplace: () => edit(replacing: relay),
              )
            : null,
        status: _loading
            ? LinearProgressIndicator(semanticsLabel: l10n.loading)
            : notRead == null
            ? null
            : _RelaysProblem(
                text: l10n.relayListNotRead(notRead),
                onRetry: _load,
              ),
      );
    },
  );
}

/// Reads a list of file servers when the screen opens.
mixin _ServerListReader<W extends StatefulWidget> on State<W> {
  Nip01Event? _current;
  var _loading = true;

  /// Why the list was not read. Nothing is saved then.
  String? _notRead;

  ServerListEditor get _editor;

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
      final current = await _editor.read();
      if (!mounted) return;
      _current = current;
    } on ServerListNotReadException catch (e) {
      _notRead = e.reason;
    }
    if (mounted) setState(() => _loading = false);
  }
}

/// Where the identity puts the files it sends by link and its picture (kind
/// 10063).
class _BlossomServers extends StatefulWidget {
  final ServerListEditor editor;

  const _BlossomServers({required this.editor});

  @override
  State<_BlossomServers> createState() => _BlossomServersState();
}

class _BlossomServersState extends State<_BlossomServers>
    with _ServerListReader {
  @override
  ServerListEditor get _editor => widget.editor;

  /// Used while the identity names none.
  static final _defaultHosts = [
    if (fileServer != '') fileServer,
    ...defaultBlossomServers,
  ].map((server) => Uri.parse(server).authority).join(', ');

  Future<void> _save(List<String> servers) async {
    final saved = await _editor.save(current: _current, servers: servers);
    if (mounted) setState(() => _current = saved);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final current = _current;
    final servers = current == null
        ? const <BlossomServerUrl>[]
        : blossomServersOf(current);
    final notRead = _notRead;
    final none = l10n.blossomServersNone(_defaultHosts);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _EditableTitle(
          title: l10n.blossomServers,
          onEdit: _loading || notRead != null
              ? null
              : () => showFileServersDialog(
                  context,
                  title: l10n.blossomServers,
                  helper: l10n.blossomServersHelper,
                  whenEmpty: none,
                  initial: servers,
                  offered: defaultBlossomServers,
                  folded: {l10n.otherBlossomServers: otherBlossomServers},
                  onSave: _save,
                ),
        ),
        _Description(l10n.blossomServersBody),
        const SizedBox(height: 8),
        if (_loading)
          LinearProgressIndicator(semanticsLabel: l10n.loading)
        else if (notRead != null)
          _RelaysProblem(text: l10n.serverListNotRead(notRead), onRetry: _load)
        else if (servers.isEmpty)
          Text(none),
        for (final server in servers) FileServerTile(server: server),
      ],
    );
  }
}

/// Where the identity receives the files sent to it (kind 11708), read when
/// the screen opens.
class _InboxServers extends StatefulWidget {
  final ServerListEditor editor;

  const _InboxServers({required this.editor});

  @override
  State<_InboxServers> createState() => _InboxServersState();
}

class _InboxServersState extends State<_InboxServers> with _ServerListReader {
  @override
  ServerListEditor get _editor => widget.editor;

  var _saving = false;
  String? _failure;

  static final _offered = Uri.parse(defaultInboxServer);

  Future<void> _save(List<String> servers) async {
    final saved = await _editor.save(
      current: _current,
      servers: [for (final server in servers) Uri.parse(server).origin],
    );
    if (mounted) {
      setState(() {
        _current = saved;
        _failure = null;
      });
    }
  }

  /// Adds the server offered under the list, in one click.
  Future<void> _addOffered(List<String> servers) async {
    final l10n = context.l10n;
    setState(() {
      _saving = true;
      _failure = null;
    });
    try {
      await _save([...servers, _offered.origin]);
    } on SignerRequestException catch (e) {
      _failure = l10n.signerDidNotAnswer('$e');
    }
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final servers = inboxServersIn(_current);
    final canOffer = !servers.contains(_offered.origin) && !_loading;
    final notRead = _notRead;
    final canEdit = !_loading && !_saving && notRead == null;
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _EditableTitle(
            title: l10n.inboxServers,
            onEdit: canEdit
                ? () => showFileServersDialog(
                    context,
                    title: l10n.inboxServers,
                    helper: l10n.inboxServersHelper,
                    whenEmpty: l10n.inboxServersNone,
                    initial: servers.map(BlossomServerUrl.parse).toList(),
                    offered: const [defaultInboxServer],
                    onSave: _save,
                  )
                : null,
          ),
          _Description(l10n.inboxServersBody),
          const SizedBox(height: 8),
          if (_loading)
            LinearProgressIndicator(semanticsLabel: l10n.loading)
          else if (notRead != null)
            _RelaysProblem(
              text: l10n.serverListNotRead(notRead),
              onRetry: _load,
            )
          else if (servers.isEmpty)
            Text(l10n.inboxServersNone),
          for (final server in servers) FileServerTile(server: server),
          if (canOffer && notRead == null)
            _Actions([
              TextButton.icon(
                icon: const Icon(Icons.add, size: 18),
                label: Text(l10n.receiveFilesOn(_offered.host)),
                onPressed: canEdit ? () => _addOffered(servers) : null,
              ),
            ]),
          if (_failure case final failure?) ErrorText(failure),
        ],
      ),
    );
  }
}
