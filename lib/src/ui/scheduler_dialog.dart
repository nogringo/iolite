import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/scheduler_client.dart';
import '../chat/scheduler_directory.dart';
import '../config.dart';
import '../profiles.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'link_text.dart';

String scheduleProblemText(AppLocalizations l10n, ScheduleException e) =>
    switch (e.problem) {
      ScheduleProblem.recipientNotFound => l10n.scheduleNowhere,
      ScheduleProblem.schedulerNotFound => l10n.schedulerNowhere,
      ScheduleProblem.unreachable => l10n.schedulerUnreachable,
      ScheduleProblem.refused => l10n.schedulerRefused(e.details),
    };

String schedulerNames(ChatService chat, Iterable<Scheduler> schedulers) =>
    schedulers.map(chat.schedulerNameOf).join(', ');

/// Has the user pick the services that hold their messages until their time.
Future<void> showSchedulersDialog(BuildContext context, ChatService chat) =>
    showDialog<void>(
      context: context,
      builder: (_) => _SchedulersDialog(chat: chat),
    );

class _SchedulersDialog extends StatefulWidget {
  final ChatService chat;

  const _SchedulersDialog({required this.chat});

  @override
  State<_SchedulersDialog> createState() => _SchedulersDialogState();
}

class _SchedulersDialogState extends State<_SchedulersDialog> {
  final _typed = TextEditingController();

  /// Null while the relays are asked.
  List<KnownScheduler>? _found;

  /// Those in use since the dialog is open, and where: one that is unchecked
  /// stays in the list.
  final _used = <String, ({Scheduler scheduler, String name})>{};

  /// The one being tried.
  String? _trying;
  String? _error;

  ChatService get _chat => widget.chat;

  @override
  void initState() {
    super.initState();
    _keepUsed();
    _find();
  }

  void _keepUsed() {
    for (final scheduler in _chat.schedulers) {
      _used[scheduler.pubkey] = (
        scheduler: scheduler,
        name: _chat.schedulerNameOf(scheduler),
      );
    }
  }

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  Future<void> _find() async {
    final found = await _chat.schedulerDirectory.find();
    if (mounted) setState(() => _found = found);
  }

  /// The one iolite proposes, those in use, then those that were found.
  List<KnownScheduler> get _offered {
    final found = _found ?? const [];
    KnownScheduler named(Scheduler scheduler, String name) =>
        found.where((known) => known.pubkey == scheduler.pubkey).firstOrNull ??
        (pubkey: scheduler.pubkey, name: name, about: null);
    final proposed = _chat.defaultScheduler;
    return {
      for (final known in [
        named(proposed, _chat.schedulerNameOf(proposed)),
        for (final (:scheduler, :name) in _used.values) named(scheduler, name),
        ...found,
      ])
        known.pubkey: known,
    }.values.toList();
  }

  void _remove(String pubkey) => setState(() {
    _chat.removeScheduler(pubkey);
    _error = null;
  });

  Future<void> _add(String pubkey, {List<RelayUrl> hints = const []}) async {
    final l10n = context.l10n;
    final name = _offered
        .where((known) => known.pubkey == pubkey)
        .firstOrNull
        ?.name;
    setState(() {
      _trying = pubkey;
      _error = null;
    });
    String? error;
    try {
      await _chat.addScheduler(
        pubkey,
        name: name,
        hints: [...hints, ?_used[pubkey]?.scheduler.relay],
      );
    } on ScheduleException catch (e) {
      error = e.problem == ScheduleProblem.unreachable
          ? l10n.schedulerSilent
          : scheduleProblemText(l10n, e);
    }
    if (!mounted) return;
    setState(() {
      _keepUsed();
      _trying = null;
      _error = error;
      if (error == null) _typed.clear();
    });
  }

  Future<void> _openGuide() async {
    final l10n = context.l10n;
    final opened = await openLink(Uri.parse(schedulerGuide));
    if (mounted) setState(() => _error = opened ? null : l10n.linkNotOpened);
  }

  void _addTyped() {
    final typed = _typed.text.trim();
    if (typed.isEmpty || _trying != null) return;
    final l10n = context.l10n;
    final (String, List<String>)? address;
    try {
      address = switch (Nip19Entity.decode(typed)) {
        Npub(:final pubkey) => (pubkey, const []),
        Nprofile(:final pubkey, :final relays) => (pubkey, relays),
        _ => null,
      };
    } on FormatException {
      return setState(() => _error = l10n.schedulerNotAnAddress);
    }
    if (address == null) {
      return setState(() => _error = l10n.schedulerNotAnAddress);
    }
    final (pubkey, relays) = address;
    _add(pubkey, hints: relays.map(RelayUrl.tryParse).nonNulls.toList());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final busy = _trying != null;
    final offered = _offered;
    final picked = {for (final scheduler in _chat.schedulers) scheduler.pubkey};
    final canChange = !busy && _chat.canWrite;
    final canAdd = canChange && picked.length < kMaxSchedulers;
    final isTyped = busy && !offered.any((known) => known.pubkey == _trying);
    return AlertDialog(
      title: Text(l10n.schedulers(2)),
      contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 24),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(l10n.schedulersHelper(kMaxSchedulers)),
            ),
            for (final (:pubkey, :name, :about) in offered)
              CheckboxListTile(
                value: picked.contains(pubkey),
                // one has to stay
                enabled: picked.contains(pubkey)
                    ? canChange && picked.length > 1
                    : canAdd,
                onChanged: (isPicked) =>
                    isPicked! ? _add(pubkey) : _remove(pubkey),
                controlAffinity: ListTileControlAffinity.leading,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                title: Text(
                  name ?? shortNpub(pubkey),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  [
                    if (pubkey == _chat.defaultScheduler.pubkey)
                      l10n.schedulerProposed
                    else if (name != null)
                      shortNpub(pubkey),
                    ?about,
                  ].join('\n'),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                secondary: SizedBox.square(
                  dimension: 16,
                  child: pubkey == _trying ? const _Working() : null,
                ),
              ),
            if (_found == null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: LinearProgressIndicator(
                  semanticsLabel: l10n.schedulersLookedFor,
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: TextField(
                controller: _typed,
                enabled: canAdd,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: l10n.schedulerOther,
                  hintText: 'npub1...',
                  suffixIcon: isTyped
                      ? const Padding(
                          padding: EdgeInsets.all(16),
                          child: SizedBox.square(
                            dimension: 16,
                            child: _Working(),
                          ),
                        )
                      : IconButton(
                          tooltip: l10n.schedulerUse,
                          icon: const Icon(Icons.check),
                          onPressed: canAdd ? _addTyped : null,
                        ),
                ),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                onSubmitted: (_) => _addTyped(),
              ),
            ),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: ErrorText(error),
              ),
          ],
        ),
      ),
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actions: [
        TextButton.icon(
          onPressed: _openGuide,
          icon: const Icon(Icons.open_in_new, size: 18),
          label: Text(l10n.schedulerHostOwn),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.close),
        ),
      ],
    );
  }
}

class _Working extends StatelessWidget {
  const _Working();

  @override
  Widget build(BuildContext context) => CircularProgressIndicator(
    strokeWidth: 2,
    semanticsLabel: context.l10n.working,
  );
}
