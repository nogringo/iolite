import 'package:dostr_nip05/dostr_nip05.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/search.dart';
import '../profiles.dart';
import 'l10n.dart';
import 'pending_requests.dart';
import 'profile_widgets.dart';
import 'scan_screen.dart';

/// Has the user pick who a conversation is with: the people they already talk
/// to are offered, anyone else is added by their key or their address. Gives
/// null when the user gave up.
Future<Set<String>?> showNewChatDialog(
  BuildContext context, {
  required ChatService chat,
  required Profiles profiles,
  required Nip05Resolver nip05,
}) => showDialog<Set<String>>(
  context: context,
  // the dialog keeps clear of the notch itself, and covers it on a phone
  useSafeArea: false,
  builder: (_) => _NewChatDialog(chat: chat, profiles: profiles, nip05: nip05),
);

class _NewChatDialog extends StatefulWidget {
  final ChatService chat;
  final Profiles profiles;
  final Nip05Resolver nip05;

  const _NewChatDialog({
    required this.chat,
    required this.profiles,
    required this.nip05,
  });

  @override
  State<_NewChatDialog> createState() => _NewChatDialogState();
}

class _NewChatDialogState extends State<_NewChatDialog> {
  static final _separators = RegExp(r'[\s,]+');
  static final _hex = RegExp(r'^[0-9a-f]{64}$');

  /// Those the user already talks to, the latest first.
  late final _people = {
    for (final conversation in widget.chat.conversations)
      if (!widget.chat.isRequest(conversation))
        ...conversation.othersThan(widget.chat.me),
  }.where((pubkey) => pubkey != _me && !widget.chat.isBlocked(pubkey)).toList();

  final _picked = <String>{};
  final _typed = TextEditingController();
  final _focus = FocusNode();
  var _namesAsked = false;
  var _busy = false;
  String? _error;

  String get _me => widget.chat.me;

  List<String> get _parts => [
    for (final part in _typed.text.split(_separators))
      if (part.isNotEmpty) part,
  ];

  @override
  void dispose() {
    _typed.dispose();
    _focus.dispose();
    super.dispose();
  }

  static String? _pubkeyOf(String input) {
    if (_hex.hasMatch(input)) return input;
    try {
      return switch (Nip19Entity.decode(input)) {
        Npub(:final pubkey) || Nprofile(:final pubkey) => pubkey,
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }

  static bool _isAddress(String input) =>
      Nip05.canonicalIdentifier(input) != null;

  /// The people left to pick, or those that what is typed names.
  List<String> _offered() {
    final query = SearchQuery(_typed.text);
    return [
      for (final pubkey in _people)
        if (!_picked.contains(pubkey) &&
            (query.isEmpty ||
                query.matchesPeople(
                  [?widget.profiles.known(pubkey)?.name],
                  [pubkey],
                )))
          pubkey,
    ];
  }

  /// The list only asks for the names it shows, and a search reads them all.
  void _loadNames() {
    if (_namesAsked) return;
    _namesAsked = true;
    for (final pubkey in _people) {
      if (widget.profiles.known(pubkey) != null) continue;
      widget.profiles.of(pubkey).then((profile) {
        if (profile != null && mounted) setState(() {});
      }).ignore();
    }
  }

  void _setTyped(String text) => _typed.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );

  void _onTyped(String text) {
    _loadNames();
    final keys = <String>[];
    final rest = <String>[];
    for (final part in _parts) {
      final pubkey = _pubkeyOf(part);
      pubkey == null ? rest.add(part) : keys.add(pubkey);
    }
    setState(() {
      _error = null;
      if (keys.isEmpty) return;
      _picked.addAll(keys);
      _setTyped(rest.join(' '));
    });
    // a pasted list, or Enter where it breaks the line
    if (text.contains('\n')) _addTyped();
  }

  void _pick(String pubkey) {
    setState(() {
      _picked.add(pubkey);
      _error = null;
      _setTyped('');
    });
    _focus.requestFocus();
  }

  Future<void> _scan() async {
    final pubkey = await scanPubkey(context);
    if (pubkey == null || !mounted) return;
    setState(() {
      _picked.add(pubkey);
      _error = null;
    });
  }

  void _remove(String pubkey) {
    setState(() => _picked.remove(pubkey));
    _focus.requestFocus();
  }

  /// Picks who the addresses in the field point to, and says whether it held
  /// nothing else. What could not be added stays in it.
  Future<bool> _addTyped() async {
    final l10n = context.l10n;
    final parts = _parts;
    for (final part in parts) {
      if (_isAddress(part)) continue;
      setState(() => _error = l10n.notAPubkey(part));
      return false;
    }
    if (parts.isEmpty) {
      _setTyped('');
      return true;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final left = <String>[];
    String? error;
    final results = await Future.wait([
      for (final address in parts.toSet())
        // the key may have changed, and a retry must ask again
        widget.nip05
            .resolve(address, refresh: true)
            .then((result) => (address, result)),
    ]);
    if (!mounted) return false;
    setState(() {
      for (final (address, result) in results) {
        switch (result) {
          case Nip05Found(:final data):
            _picked.add(data.pubkey);
          case Nip05NotFound():
            left.add(address);
            error ??= l10n.addressNotFound(address);
          case Nip05ResolveError():
            left.add(address);
            error ??= l10n.addressNotLookedUp(address);
        }
      }
      _busy = false;
      _error = error;
      _setTyped(left.join(' '));
    });
    _focus.requestFocus();
    return left.isEmpty;
  }

  void _onEnter() {
    if (_busy) return;
    final parts = _parts;
    if (parts.isEmpty) {
      _start();
    } else if (_offered() case [final first, ...]
        when !parts.every(_isAddress)) {
      _pick(first);
    } else {
      _addTyped();
    }
  }

  Future<void> _start() async {
    // what was typed and not added yet is meant to be in too
    if (!await _addTyped() || !mounted || _picked.isEmpty) return;
    // a dialog cancelled during the lookup is still mounted while it fades
    // out, and the pop would close the screen under it
    if (ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.of(context).pop(_picked);
  }

  Widget _chip(String pubkey) => FutureBuilder(
    key: ValueKey(pubkey),
    future: widget.profiles.of(pubkey),
    builder: (context, snapshot) {
      final name = snapshot.data?.name ?? shortNpub(pubkey);
      return InputChip(
        avatar: Avatar(
          chat: widget.chat,
          profiles: widget.profiles,
          pubkey: pubkey,
          radius: 12,
        ),
        label: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
        deleteButtonTooltipMessage: context.l10n.removePerson(name),
        onDeleted: _busy ? null : () => _remove(pubkey),
      );
    },
  );

  Widget _list(bool addressTyped) {
    final scheme = Theme.of(context).colorScheme;
    final offered = _offered();
    if (offered.isEmpty) {
      // neither an address nor the start of one is a name nobody has
      if (_typed.text.trim().isEmpty ||
          addressTyped ||
          _typed.text.contains('@')) {
        return const SizedBox();
      }
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Semantics(
          liveRegion: true,
          child: Text(
            context.l10n.nothingFound(_typed.text.trim()),
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }
    // the one Enter picks
    final marked = _typed.text.trim().isEmpty || addressTyped
        ? null
        : offered.first;
    // its own Material, or the tiles would paint past the list as it scrolls
    return Material(
      type: MaterialType.transparency,
      child: ListView.builder(
        padding: EdgeInsets.zero,
        itemCount: offered.length,
        itemBuilder: (context, index) {
          final pubkey = offered[index];
          return ListTile(
            key: ValueKey(pubkey),
            enabled: !_busy,
            selected: pubkey == marked,
            selectedTileColor: scheme.surfaceContainerHighest,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            leading: Avatar(
              chat: widget.chat,
              profiles: widget.profiles,
              pubkey: pubkey,
            ),
            title: ProfileName(profiles: widget.profiles, pubkey: pubkey),
            onTap: () => _pick(pubkey),
          );
        },
      ),
    );
  }

  Widget _field(bool addressTyped) {
    final l10n = context.l10n;
    return TextField(
      controller: _typed,
      focusNode: _focus,
      autofocus: true,
      readOnly: _busy,
      // not one line, which would glue the lines of a pasted list
      minLines: 1,
      maxLines: 4,
      keyboardType: TextInputType.emailAddress,
      textInputAction: TextInputAction.done,
      autocorrect: false,
      enableSuggestions: false,
      onChanged: _onTyped,
      // in place of the default, which would leave the field
      onEditingComplete: _onEnter,
      decoration: InputDecoration(
        labelText: l10n.recipients,
        suffixIcon: _busy
            ? Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    semanticsLabel: l10n.working,
                  ),
                ),
              )
            : addressTyped
            ? IconButton(
                tooltip: l10n.addPerson(_parts.join(', ')),
                icon: const Icon(Icons.add),
                onPressed: _addTyped,
              )
            : IconButton(
                tooltip: l10n.scanQrCode,
                icon: const Icon(Icons.qr_code_scanner),
                onPressed: _scan,
              ),
        helperText: l10n.recipientsHelper,
        helperMaxLines: 3,
        errorText: _error,
        errorMaxLines: 3,
      ),
    );
  }

  Widget _content(bool addressTyped) => LayoutBuilder(
    builder: (context, constraints) {
      // a phone on its side with its keyboard open only has room for the field
      final listed = _people.isNotEmpty && constraints.maxHeight >= 160;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: constraints.maxHeight * (listed ? 0.6 : 1),
            ),
            child: SingleChildScrollView(
              // the field shows first when many are picked
              reverse: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_picked.isNotEmpty)
                    Wrap(
                      spacing: 8,
                      children: [for (final pubkey in _picked) _chip(pubkey)],
                    ),
                  // room for the label, which the scroll view would cut
                  const SizedBox(height: 8),
                  _field(addressTyped),
                ],
              ),
            ),
          ),
          if (listed) ...[
            const SizedBox(height: 8),
            Expanded(child: _list(addressTyped)),
          ],
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final parts = _parts;
    final addressTyped = parts.isNotEmpty && parts.every(_isAddress);
    final group = _picked.where((pubkey) => pubkey != _me).length > 1;
    final start = FilledButton(
      onPressed: _busy || (_picked.isEmpty && !addressTyped) ? null : _start,
      child: Text(group ? l10n.startGroup : l10n.start),
    );
    // on a phone the keyboard would leave no room to a list in a window
    if (MediaQuery.sizeOf(context).shortestSide < 600) {
      return Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(
            leading: const CloseButton(),
            title: Text(l10n.newConversation),
          ),
          body: SafeArea(
            child: BelowRequests(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: _content(addressTyped)),
                    const SizedBox(height: 8),
                    start,
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    return SafeArea(
      child: AlertDialog(
        title: Text(l10n.newConversation),
        content: SizedBox(
          width: 420,
          // the same height whatever is found, so that nothing moves
          height: _people.isEmpty ? null : 380,
          child: _content(addressTyped),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.cancel),
          ),
          start,
        ],
      ),
    );
  }
}
