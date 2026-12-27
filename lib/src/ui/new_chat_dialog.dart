import 'dart:async';

import 'package:dostr_nip05/dostr_nip05.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../chat/search.dart';
import '../people_search.dart';
import '../profiles.dart';
import 'l10n.dart';
import 'pending_requests.dart';
import 'profile_widgets.dart';
import 'scan_screen.dart';

/// Has the user pick who a conversation is with: the people they already talk
/// to are offered, then those they follow, then those [search] finds by their
/// name, and anyone is added by their key or their address. The notes to oneself
/// open at once. Gives null when the user gave up.
Future<Set<String>?> showNewChatDialog(
  BuildContext context, {
  required ChatService chat,
  required Profiles profiles,
  required Nip05Resolver nip05,
  required PeopleSearch? search,
}) => showDialog<Set<String>>(
  context: context,
  // the dialog keeps clear of the notch itself, and covers it on a phone
  useSafeArea: false,
  builder: (_) => _NewChatDialog(
    chat: chat,
    profiles: profiles,
    nip05: nip05,
    search: search,
  ),
);

class _NewChatDialog extends StatefulWidget {
  final ChatService chat;
  final Profiles profiles;
  final Nip05Resolver nip05;
  final PeopleSearch? search;

  const _NewChatDialog({
    required this.chat,
    required this.profiles,
    required this.nip05,
    required this.search,
  });

  @override
  State<_NewChatDialog> createState() => _NewChatDialogState();
}

class _NewChatDialogState extends State<_NewChatDialog> {
  static final _separators = RegExp(r'[\s,]+');
  static final _hex = RegExp(r'^[0-9a-f]{64}$');
  static const _typingPause = Duration(milliseconds: 300);
  static const _namesPatience = Duration(seconds: 2);

  /// Those the user already talks to, the latest first, then the others they
  /// gave a name.
  late final _people = {
    for (final conversation in widget.chat.conversations)
      if (!widget.chat.isRequest(conversation))
        ...conversation.othersThan(widget.chat.me),
    ...widget.chat.named,
  }.where((pubkey) => pubkey != _me && !widget.chat.isBlocked(pubkey)).toList();

  /// Those the user follows besides [_people], by their name. They come all at
  /// once when their names are read, so that nothing moves after that.
  List<String> _follows = const [];
  Set<String>? _followsSeen;
  var _awaitsFollows = false;

  final _picked = <String>{};
  final _typed = TextEditingController();
  final _focus = FocusNode();
  var _namesAsked = false;
  var _busy = false;
  String? _error;

  /// Those the search found for [_foundFor], null when it did not answer. They
  /// stay while a longer name is looked for.
  List<FoundPerson>? _found = const [];
  String? _foundFor;
  Timer? _typing;

  String get _me => widget.chat.me;

  List<String> get _parts => [
    for (final part in _typed.text.split(_separators))
      if (part.isNotEmpty) part,
  ];

  /// The name to search for, null when what is typed is none.
  String? get _name {
    final typed = _typed.text.trim();
    return widget.search != null && PeopleSearch.mayBeName(typed)
        ? typed
        : null;
  }

  @override
  void initState() {
    super.initState();
    _offerFollows();
    // right after a login, the relays did not give them yet
    widget.chat.addListener(_offerFollows);
  }

  @override
  void dispose() {
    widget.chat.removeListener(_offerFollows);
    _typing?.cancel();
    _typed.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _offerFollows() async {
    final follows = widget.chat.follows;
    if (setEquals(follows, _followsSeen)) return;
    _followsSeen = follows;
    final pubkeys = [
      for (final pubkey in follows)
        if (_hex.hasMatch(pubkey) &&
            pubkey != _me &&
            !_people.contains(pubkey) &&
            !widget.chat.isBlocked(pubkey))
          pubkey,
    ];
    if (pubkeys.isEmpty) return;
    setState(() => _awaitsFollows = _follows.isEmpty);
    final reading = widget.profiles.readMeanwhile(pubkeys);
    // the names that come too late show where their npub was
    reading.then((_) {
      if (mounted) setState(() {});
    }).ignore();
    try {
      await reading.timeout(_namesPatience);
    } on Object {
      // those without a name are offered too
    }
    if (!mounted || !identical(follows, _followsSeen)) return;
    setState(() {
      _follows = _byName(pubkeys);
      _awaitsFollows = false;
    });
  }

  /// [pubkeys] in the order of their names, those without one at the end.
  List<String> _byName(List<String> pubkeys) {
    final names = {
      for (final pubkey in pubkeys)
        if (widget.profiles.known(pubkey)?.name case final name?)
          pubkey: foldText(name),
    };
    return [
      ...names.keys.toList()..sort((a, b) => names[a]!.compareTo(names[b]!)),
      for (final pubkey in pubkeys)
        if (!names.containsKey(pubkey)) pubkey,
    ];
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

  /// The people left to pick, or those that what is typed names. The user is
  /// there for their notes, which Enter opens only when nobody they know has
  /// the name typed.
  List<String> _offered() {
    final query = SearchQuery(_typed.text);
    final hasNotes =
        _picked.isEmpty &&
        (query.isEmpty ||
            query.matchesPeople(
              [context.l10n.notesToYourself, ?widget.profiles.known(_me)?.name],
              [_me],
            ));
    return [
      if (hasNotes && query.isEmpty) _me,
      for (final pubkey in _people.followedBy(_follows))
        if (!_picked.contains(pubkey) &&
            (query.isEmpty ||
                query.matchesPeople(
                  widget.profiles.known(pubkey)?.names ?? const [],
                  [pubkey],
                )))
          pubkey,
      if (hasNotes && !query.isEmpty) _me,
    ];
  }

  /// Those the search adds to [offered].
  List<FoundPerson> _suggested(List<String> offered) => [
    if (_name != null)
      for (final person in _found ?? const <FoundPerson>[])
        if (person.pubkey != _me &&
            !_picked.contains(person.pubkey) &&
            !offered.contains(person.pubkey) &&
            !widget.chat.isBlocked(person.pubkey))
          person,
  ];

  /// Searches for the name typed, after [pause] without another letter.
  void _look({Duration pause = _typingPause}) {
    _typing?.cancel();
    final name = _name;
    if (name == null) {
      _found = const [];
      _foundFor = null;
      return;
    }
    if (name == _foundFor && _found != null) return;
    _typing = Timer(pause, () async {
      final found = await widget.search!.find(name);
      if (!mounted || _name != name) return;
      setState(() {
        _found = found;
        _foundFor = name;
      });
    });
  }

  /// The list only asks for the names it shows, and a search reads them all.
  void _loadNames() {
    if (_namesAsked) return;
    _namesAsked = true;
    for (final pubkey in _people) {
      if (widget.profiles.known(pubkey)?.publicName != null) continue;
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
      if (keys.isNotEmpty) {
        _picked.addAll(keys);
        _setTyped(rest.join(' '));
      }
      _look();
    });
    // a pasted list, or Enter where it breaks the line
    if (text.contains('\n')) _addTyped();
  }

  void _pick(String pubkey) {
    if (pubkey == _me) return _close({_me});
    setState(() {
      _picked.add(pubkey);
      _error = null;
      _setTyped('');
      _look();
    });
    _focus.requestFocus();
  }

  void _pickFound(FoundPerson person) {
    widget.profiles.showMeanwhile(person.pubkey, person.profile);
    _pick(person.pubkey);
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
      return;
    }
    if (parts.every(_isAddress)) {
      _addTyped();
      return;
    }
    final offered = _offered();
    final name = _name;
    if (offered.isNotEmpty) {
      _pick(offered.first);
    } else if (name == null) {
      _addTyped();
    } else if (name != _foundFor || _found == null) {
      setState(() => _foundFor = null);
      _look(pause: Duration.zero);
    } else if (_suggested(offered) case [final first, ...]) {
      _pickFound(first);
    }
  }

  Future<void> _start() async {
    // what was typed and not added yet is meant to be in too
    if (!await _addTyped() || !mounted || _picked.isEmpty) return;
    _close(_picked);
  }

  void _close(Set<String> picked) {
    // a dialog that was closed is still mounted while it fades out, and the
    // pop would close the screen under it
    if (ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.of(context).pop(picked);
  }

  Widget _chip(String pubkey) => FutureBuilder(
    key: ValueKey(pubkey),
    initialData: widget.profiles.known(pubkey),
    future: widget.profiles.of(pubkey),
    builder: (context, _) {
      final name = widget.profiles.nameOf(pubkey);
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

  Widget _working() => Center(
    child: CircularProgressIndicator(semanticsLabel: context.l10n.working),
  );

  /// In place of an empty list: that the search goes on, or what it came to.
  Widget _noOne(String typed) {
    final l10n = context.l10n;
    final name = _name;
    if (name != null && name != _foundFor) return _working();
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Semantics(
        liveRegion: true,
        child: Text(
          _found == null ? l10n.searchSilent : l10n.nobodyFound(typed),
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _list(bool addressTyped) {
    final scheme = Theme.of(context).colorScheme;
    final typed = _typed.text.trim();
    final offered = _offered();
    final suggested = _suggested(offered);
    if (offered.isEmpty && suggested.isEmpty) {
      // neither an address nor the start of one is a name nobody has
      if (addressTyped || typed.contains('@')) return const SizedBox();
      if (_awaitsFollows) return _working();
      return typed.isEmpty ? const SizedBox() : _noOne(typed);
    }
    // the one Enter picks, which is not known while the search goes on
    final marked =
        typed.isNotEmpty &&
        !addressTyped &&
        (offered.isNotEmpty || _name == _foundFor);
    final isWaiting = _awaitsFollows && offered.every((one) => one == _me);
    // its own Material, or the tiles would paint past the list as it scrolls
    return Material(
      type: MaterialType.transparency,
      child: ListTileTheme.merge(
        selectedTileColor: scheme.surfaceContainerHighest,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: ListView.builder(
          padding: EdgeInsets.zero,
          itemCount: offered.length + suggested.length + (isWaiting ? 1 : 0),
          itemBuilder: (context, index) {
            if (index == offered.length + suggested.length) {
              return Padding(
                padding: const EdgeInsets.all(16),
                child: _working(),
              );
            }
            final selected = marked && index == 0;
            if (index >= offered.length) {
              final person = suggested[index - offered.length];
              return _FoundTile(
                key: ValueKey(person.pubkey),
                person: person,
                nip05: widget.nip05,
                isStranger: widget.chat.isStranger(person.pubkey),
                enabled: !_busy,
                selected: selected,
                onTap: () => _pickFound(person),
              );
            }
            final pubkey = offered[index];
            final isMe = pubkey == _me;
            final isContact = isMe || _people.contains(pubkey);
            // the relays of someone the user follows are asked once picked, or
            // going through the list would connect to those of everyone
            final profile = isContact ? null : widget.profiles.known(pubkey);
            final picture = profile?.picture;
            return ListTile(
              key: ValueKey(pubkey),
              enabled: !_busy,
              selected: selected,
              leading: isContact
                  ? Avatar(
                      chat: widget.chat,
                      profiles: widget.profiles,
                      pubkey: pubkey,
                    )
                  : AvatarCircle(
                      pubkey: pubkey,
                      name: profile?.name,
                      picture: picture == null ? null : NetworkImage(picture),
                    ),
              title: isMe
                  ? Text(context.l10n.notesToYourself)
                  : isContact
                  ? ProfileName(profiles: widget.profiles, pubkey: pubkey)
                  : Text(
                      profile?.name ?? shortNpub(pubkey),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              onTap: () => _pick(pubkey),
            );
          },
        ),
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
      final listed = constraints.maxHeight >= 160;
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
          height: 380,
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

/// Someone the search found. Many go by the same name, so their address tells
/// them apart once their domain confirms it, and their npub until then.
class _FoundTile extends StatefulWidget {
  final FoundPerson person;
  final Nip05Resolver nip05;

  /// Whether they wait among the requests: no server is told who looks.
  final bool isStranger;
  final bool enabled;
  final bool selected;
  final VoidCallback onTap;

  const _FoundTile({
    super.key,
    required this.person,
    required this.nip05,
    required this.isStranger,
    required this.enabled,
    required this.selected,
    required this.onTap,
  });

  @override
  State<_FoundTile> createState() => _FoundTileState();
}

class _FoundTileState extends State<_FoundTile> {
  String? _address;

  @override
  void initState() {
    super.initState();
    if (!widget.isStranger) _checkAddress();
  }

  Future<void> _checkAddress() async {
    final (:pubkey, :profile) = widget.person;
    final address = Nip05.canonicalIdentifier(profile.address ?? '');
    if (address == null) return;
    final result = await widget.nip05.check(nip05: address, pubkey: pubkey);
    if (!mounted || result is! Nip05Verified) return;
    // the address of a whole domain is shown as the domain alone
    setState(() => _address = address.replaceFirst(RegExp('^_@'), ''));
  }

  @override
  Widget build(BuildContext context) {
    final (:pubkey, :profile) = widget.person;
    final picture = widget.isStranger ? null : profile.picture;
    return ListTile(
      enabled: widget.enabled,
      selected: widget.selected,
      leading: AvatarCircle(
        pubkey: pubkey,
        name: profile.name,
        picture: picture == null ? null : NetworkImage(picture),
      ),
      title: Text(
        profile.name ?? shortNpub(pubkey),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        _address ?? shortNpub(pubkey),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: widget.onTap,
    );
  }
}
