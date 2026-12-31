import 'dart:async';

import 'package:collection/collection.dart';
import 'package:dostr_core/dostr_core.dart' show SignerRequestException;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../allowlist.dart';
import '../browser_page.dart';
import '../calls/calls.dart';
import '../chat/chat_service.dart';
import '../chat/models.dart';
import '../chat/search.dart';
import '../config.dart';
import '../link_previews.dart';
import '../links.dart';
import '../profiles.dart';
import '../push/message_notifications.dart' show NotificationTarget;
import '../push/push_subscriptions.dart';
import '../services.dart';
import '../shares.dart';
import '../storage/asked_files.dart';
import '../updates.dart';
import 'backup_dialog.dart';
import 'centered_scroll.dart';
import 'chat_view.dart';
import 'conversation_actions.dart';
import 'conversation_dialog.dart';
import 'copy_button.dart';
import 'data_key_dialog.dart';
import 'data_relays_dialog.dart';
import 'edit_profile_screen.dart';
import 'file_widgets.dart';
import 'form_widgets.dart';
import 'given_file.dart';
import 'identity_menu.dart';
import 'keys_screen.dart';
import 'l10n.dart';
import 'link_text.dart';
import 'lost_files.dart';
import 'menu_item.dart';
import 'message_cards.dart';
import 'message_times.dart';
import 'moderation.dart';
import 'name_offer.dart';
import 'new_chat_dialog.dart';
import 'notifications_dialog.dart';
import 'npub_dialog.dart';
import 'profile_widgets.dart';
import 'qr_code.dart';
import 'removal.dart';
import 'scheduled_messages.dart';
import 'settings_screen.dart';
import 'theme.dart';
import 'window_header.dart';

class HomeScreen extends StatefulWidget {
  final Session session;
  final NostrLinks links;

  /// Null where iolite is not in the share menu.
  final Shares? shares;

  /// Null where iolite cannot be woken for new messages.
  final PushSubscriptions? push;

  /// What the user tapped in a notification.
  final ValueNotifier<NotificationTarget?>? toOpen;

  /// Null where the user cannot call.
  final Calls? calls;

  /// Whose requests come first, null where none do.
  final Allowlist? allowlist;

  /// Null where a store updates iolite.
  final Updates? updates;

  const HomeScreen({
    super.key,
    required this.session,
    required this.links,
    this.shares,
    this.push,
    this.toOpen,
    this.calls,
    this.allowlist,
    this.updates,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  /// The width that shows a conversation next to the list.
  static const _wideFrom = 840;

  /// The conversation next to the list.
  String? _openId;
  MessageTarget? _target;

  /// What waits to be sent in the open conversation from the start.
  GivenFiles? _given;

  /// Keeps what the user does in it when [_fitWindow] moves it.
  var _openKey = GlobalKey();

  /// The conversation on a screen of its own, null once the user left it.
  _OwnScreen? _ownScreen;

  /// Whether the user is picking a conversation for what another app shared.
  bool _isSharing = false;

  /// Whether the list shows what strangers wrote, instead of the rest.
  bool _inRequests = false;

  /// Whether it shows the conversations the user archived.
  bool _inArchive = false;
  final _search = TextEditingController();
  String _query = '';

  /// What the search found in the messages that were not read yet.
  final _found = <ChatMessage>[];
  StreamSubscription<List<ChatMessage>>? _searching;

  ChatService get _chat => widget.session.chat!;
  Profiles get _profiles => widget.session.profiles;
  LinkPreviews? get _linkPreviews => widget.session.services.linkPreviews;

  @override
  void initState() {
    super.initState();
    widget.links.addListener(_openLink);
    widget.toOpen?.addListener(_openTarget);
    widget.shares?.addListener(_openShared);
    if (widget.links.value != null ||
        widget.toOpen?.value != null ||
        widget.shares?.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _openLink();
        _openTarget();
        _openShared();
      });
    }
    if (mayLoseFiles) unawaited(_openLostFiles());
  }

  bool get _isWide => MediaQuery.sizeOf(context).width >= _wideFrom;

  /// Called when the window changes, and when what was over this screen closes.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isCovered = !(ModalRoute.isCurrentOf(context) ?? true);
    if (_isWide ? _ownScreen != null : _openId != null && !isCovered) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _fitWindow());
    }
  }

  /// Moves the open conversation next to the list, or to a screen of its own.
  void _fitWindow() {
    if (!mounted) return;
    final focused = FocusManager.instance.primaryFocus;
    if (_isWide) {
      final own = _ownScreen;
      if (own == null) return;
      Navigator.of(context).removeRoute(own.route);
      setState(() {
        _ownScreen = null;
        _openId = own.id;
        _openKey = own.key;
        _target = own.target;
        _given = null;
      });
    } else {
      final open = _chat.conversationById(_openId);
      if (open == null || !(ModalRoute.isCurrentOf(context) ?? true)) return;
      _openAlone(open, key: _openKey, target: _target, isMoved: true);
    }
    // a field loses the focus as it moves
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (focused is FocusScopeNode) return;
      if (focused?.context?.mounted ?? false) focused!.requestFocus();
    });
  }

  @override
  void dispose() {
    widget.links.removeListener(_openLink);
    widget.toOpen?.removeListener(_openTarget);
    widget.shares?.removeListener(_openShared);
    _searching?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _searchFor(String query) {
    if (_query.isEmpty && query.isNotEmpty) _loadNames();
    _searching?.cancel();
    setState(() {
      _query = query;
      _found.clear();
      final words = SearchQuery(query);
      _searching = words.isEmpty || !_chat.hasUnreadBack
          ? null
          : searchOlder(_chat, words).listen((found) {
              if (found.isNotEmpty) setState(() => _found.addAll(found));
            }, onDone: () => setState(() => _searching = null));
    });
  }

  void _clearSearch() {
    _search.clear();
    _searchFor('');
  }

  /// A search reads the names of every conversation, and the list only asked
  /// for those it showed.
  void _loadNames() {
    final unknown = {
      for (final conversation in _chat.conversations)
        for (final pubkey in conversation.othersThan(_chat.me))
          if (_profiles.known(pubkey)?.publicName == null) pubkey,
    };
    for (final pubkey in unknown) {
      _profiles.of(pubkey).then((profile) {
        if (profile != null && mounted && _query.isNotEmpty) {
          setState(() {});
        }
      }).ignore();
    }
  }

  /// Opens [conversation] at the message [at], or at its latest, with [given] to
  /// be sent.
  void _open(
    Conversation conversation, {
    required bool wide,
    ChatMessage? at,
    GivenFiles? given,
  }) {
    final target = at == null ? null : MessageTarget(at.id);
    if (!wide) {
      _openAlone(conversation, key: GlobalKey(), target: target, given: given);
      return;
    }
    setState(() {
      if (conversation.id != _openId) _openKey = GlobalKey();
      _openId = conversation.id;
      _target = target;
      _given = given;
    });
    // once, even if the conversation is built anew
    WidgetsBinding.instance.addPostFrameCallback((_) => _given = null);
  }

  /// Opens [conversation] on a screen of its own, which shows at once when it
  /// [isMoved] there.
  void _openAlone(
    Conversation conversation, {
    required GlobalKey key,
    MessageTarget? target,
    GivenFiles? given,
    bool isMoved = false,
  }) {
    Widget screen(BuildContext context) => _alone(
      conversation,
      key: key,
      target: target,
      given: given,
      onRemoved: () => Navigator.of(context).pop(),
    );
    final route = isMoved
        ? _MovedRoute(builder: screen)
        : MaterialPageRoute<void>(builder: screen);
    setState(() => _openId = null);
    _ownScreen = (route: route, id: conversation.id, key: key, target: target);
    Navigator.of(context).push(route).whenComplete(() {
      if (_ownScreen?.route == route) _ownScreen = null;
    });
  }

  Widget _alone(
    Conversation conversation, {
    required GlobalKey key,
    required MessageTarget? target,
    required GivenFiles? given,
    required VoidCallback onRemoved,
  }) => Scaffold(
    body: SafeArea(
      child: ChatView(
        key: key,
        chat: _chat,
        profiles: _profiles,
        conversation: conversation,
        isListed: _isListedRequest(conversation),
        showBack: true,
        target: target,
        onRemoved: onRemoved,
        linkPreviews: _linkPreviews,
        onOpen: _openAbove,
        calls: widget.calls,
        given: given,
        // the home screen, which says it too, is out of sight
        nameOffer: NameBar(widget.session, next: ErasureBar(widget.session)),
      ),
    ),
  );

  /// Opens [conversation] in place of any other, with [given] to be sent.
  void _openAbove(Conversation conversation, {GivenFiles? given}) {
    Navigator.of(context).popUntil((route) => route.isFirst);
    _open(conversation, wide: _isWide, given: given);
  }

  /// Opens the conversation with whom the link names.
  Future<void> _openLink() async {
    final link = widget.links.take();
    if (link == null) return;
    final pubkey = pubkeyIn(link);
    if (pubkey == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.l10n.linkNamesNobody)));
      return;
    }
    await _chat.opened;
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    _open(_chat.conversationWith({pubkey}), wide: _isWide);
  }

  /// Opens the conversation of the notification the user tapped.
  Future<void> _openTarget() async {
    final target = widget.toOpen?.value;
    if (target == null || target.pubkey != _chat.me) return;
    widget.toOpen!.value = null;
    await _chat.opened;
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    final conversation = _chat.conversationById(target.conversationId);
    if (conversation == null) return;
    _open(conversation, wide: _isWide);
  }

  /// Has the user pick the conversation for what another app shared, and opens
  /// it with that ready to be sent.
  Future<void> _openShared() async {
    if (widget.shares?.value == null || _isSharing) return;
    _isSharing = true;
    await _chat.opened;
    if (!mounted) return;
    final to = await showDialog<Conversation>(
      context: context,
      builder: (context) => ConversationDialog(
        chat: _chat,
        profiles: _profiles,
        title: context.l10n.shareWith,
        onNew: () => _pickPeople(context),
      ),
    );
    _isSharing = false;
    if (!mounted) return;
    // the last of what came while the user was picking
    final given = widget.shares!.take();
    if (to == null) return given?.discard();
    _openAbove(to, given: given);
  }

  /// Opens the conversation or the profile the user was picking files or taking
  /// a photo for when Android ended iolite, with what they gave.
  Future<void> _openLostFiles() async {
    await _chat.opened;
    final asked = _chat.store.asked;
    final purpose = await asked.read();
    if (purpose == null) return;
    bool isOver() => !mounted || FilesRequest.isAnyOpen;
    final lost = await lostFiles(isAnswered: isOver);
    if (isOver()) return lost.discard();
    await asked.put(null);
    if (lost.files.isEmpty) return;
    if (!mounted) return lost.discard();
    Navigator.of(context).popUntil((route) => route.isFirst);
    switch (purpose) {
      case ForConversation(:final others):
        _open(_chat.conversationWith(others), wide: _isWide, given: lost);
      case ForProfile(:final name):
        openProfile(context, widget.session.profile!, name: name, given: lost);
    }
  }

  Future<Set<String>?> _pickPeople(BuildContext context) => showNewChatDialog(
    context,
    chat: _chat,
    profiles: _profiles,
    nip05: widget.session.services.nip05,
    search: widget.session.services.peopleSearch,
  );

  Future<void> _newChat({required bool wide}) async {
    final others = await _pickPeople(context);
    if (others == null || !mounted) return;
    _open(_chat.conversationWith(others), wide: wide);
  }

  void _openNotes({required bool wide}) =>
      _open(_chat.conversationWith({_chat.me}), wide: wide);

  Future<void> _removeRequests(List<Conversation> requests) async {
    if (!await confirmRemoveRequests(context, _chat, requests)) return;
    if (mounted && requests.any((request) => request.id == _openId)) {
      setState(() => _openId = null);
    }
  }

  /// Null for a single request, which has its own way out.
  Widget? _deleteRequests(List<Conversation> requests) => requests.length < 2
      ? null
      : IconButton(
          tooltip: context.l10n.deleteRequests,
          icon: const Icon(Icons.delete_sweep_outlined),
          onPressed: _chat.canWrite ? () => _removeRequests(requests) : null,
        );

  void _openSettings() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => SettingsScreen(
        session: widget.session,
        push: widget.push,
        updates: widget.updates,
      ),
    ),
  );

  void _openKeys() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => KeysScreen(session: widget.session),
    ),
  );

  void _allowWriting() {
    final key = _chat.unreachableKeys.firstWhereOrNull((key) => key.isActive);
    if (key == null) return _openKeys();
    showWriteFromHereDialog(context, widget.session, key);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= _wideFrom;
      return ListenableBuilder(
        listenable: Listenable.merge([
          _chat,
          widget.push,
          widget.allowlist,
          widget.updates,
        ]),
        builder: (context, _) {
          final open = _chat.conversationById(_openId);
          if (!wide && open != null) {
            // until [_fitWindow] gives it a screen
            return _alone(
              open,
              key: _openKey,
              target: _target,
              given: _given,
              onRemoved: () => setState(() => _openId = null),
            );
          }
          final list = _list(wide);
          if (!wide) return list;
          return Scaffold(
            body: SafeArea(
              child: Row(
                children: [
                  SizedBox(width: 340, child: _Column(child: list)),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: WindowButtons(
                      width: 0,
                      child: _Column(
                        child: open != null
                            ? ChatView(
                                key: _openKey,
                                chat: _chat,
                                profiles: _profiles,
                                conversation: open,
                                isListed: _isListedRequest(open),
                                target: _target,
                                onRemoved: () => setState(() => _openId = null),
                                linkPreviews: _linkPreviews,
                                onOpen: _openAbove,
                                calls: widget.calls,
                                given: _given,
                                nameOffer: NameBar(widget.session),
                              )
                            : _chat.conversations.isEmpty
                            ? CenteredScroll(
                                maxWidth: _Welcome.maxWidth,
                                child: _Welcome(
                                  session: widget.session,
                                  wide: true,
                                  onNew: () => _newChat(wide: true),
                                  onNotes: () => _openNotes(wide: true),
                                ),
                              )
                            : _Quiet(context.l10n.pickConversation),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );

  /// Whether [conversation] is a request from someone on the allowlist. Being
  /// named in a group is not enough: anyone can name them there.
  bool _isListedRequest(Conversation conversation) {
    final allowlist = widget.allowlist;
    return allowlist != null &&
        conversation.senders.whereNot(_chat.isBlocked).any(allowlist.has) &&
        _chat.isRequest(conversation);
  }

  Widget _list(bool wide) {
    final conversations = _chat.conversations;
    final (listed, unlisted) = (<Conversation>[], <Conversation>[]);
    for (final request in conversations.where(_chat.isRequest)) {
      (_isListedRequest(request) ? listed : unlisted).add(request);
    }
    final requests = [...listed, ...unlisted];
    final archived = <Conversation>[];
    final pinned = <Conversation>[];
    final unpinned = <Conversation>[];
    for (final conversation in conversations) {
      if (_chat.isRequest(conversation)) continue;
      (_chat.isArchived(conversation)
              ? archived
              : _chat.isPinned(conversation)
              ? pinned
              : unpinned)
          .add(conversation);
    }
    final others = [...pinned, ...unpinned];
    final l10n = context.l10n;
    final query = SearchQuery(_query);
    if (requests.isEmpty) _inRequests = false;
    if (archived.isEmpty) _inArchive = false;
    // where nothing else is, they need no place of their own
    if (_inRequests && others.isNotEmpty) {
      return _requestList(requests, wide);
    }
    if (_inArchive) return _archiveList(archived, wide);
    final rows = <Widget Function()>[
      if (requests.isNotEmpty)
        others.isEmpty
            ? () => _SectionTitle(
                l10n.messageRequests,
                action: _deleteRequests(requests),
              )
            : () => _RequestsTile(
                count: requests.length,
                onTap: () => setState(() => _inRequests = true),
              ),
      for (final conversation in others.isEmpty ? requests : others)
        () => _tile(conversation, wide),
      if (archived.isNotEmpty)
        () => _ArchiveTile(
          count: archived.length,
          onTap: () => setState(() => _inArchive = true),
        ),
    ];
    final problems = [
      if (!_chat.hasDmRelays)
        _Notice(
          axis: KeyAxis.identity,
          text: l10n.noDmRelaysNotice,
          action: l10n.receiveMessages,
          onAction: () => _chat.receiveMessagesOn(defaultMessageRelays),
        )
      else if (_chat.messageRelayRefusals.isNotEmpty ||
          _chat.goneMessageRelays.isNotEmpty)
        _RepairNotice(
          key: const ValueKey(KeyAxis.identity),
          axis: KeyAxis.identity,
          text: l10n.messagesMissingNotice,
          onRepair: widget.session.relayRepair.repairMessages,
          onDetails: _openKeys,
        ),
      if (_chat.refusingFileServers.isNotEmpty)
        _RepairNotice(
          key: const ValueKey('files'),
          axis: KeyAxis.identity,
          text: l10n.filesMissingNotice,
          onRepair: widget.session.fileServerRepair.repair,
          onDetails: _openKeys,
        ),
      if (!_chat.canWrite)
        _Notice(
          axis: KeyAxis.data,
          text: l10n.readOnlyNotice,
          action: l10n.allowWriting,
          onAction: _allowWriting,
        ),
      if (widget.session.relaysProblem != null)
        _Notice(
          axis: KeyAxis.data,
          text: l10n.dataRelaysUnreadNotice,
          action: l10n.tryAgain,
          onAction: widget.session.refreshDataRelays,
        )
      // before a repair, which would publish them
      else if (widget.session.relaysToConfirm.isNotEmpty)
        _Notice(
          axis: KeyAxis.data,
          text: l10n.publishRelaysNotice,
          action: l10n.details,
          onAction: () => showConfirmDataRelaysDialog(context, widget.session),
        )
      else if (_chat.dataRelayRefusals.isNotEmpty ||
          _chat.forgetfulDataRelays.isNotEmpty ||
          _chat.goneDataRelays.isNotEmpty)
        widget.session.relayRepair.canRepairData
            ? _RepairNotice(
                key: const ValueKey(KeyAxis.data),
                axis: KeyAxis.data,
                text: l10n.copyIncompleteNotice,
                onRepair: widget.session.relayRepair.repairData,
                onDetails: _openKeys,
              )
            : _Notice(
                axis: KeyAxis.data,
                text: l10n.copyIncompleteNotice,
                action: l10n.details,
                onAction: _openKeys,
              ),
    ];
    return Scaffold(
      appBar: WindowHeader(
        child: AppBar(
          title: _ListTitle(l10n.messages),
          actions: [
            IconButton(
              tooltip: l10n.newConversation,
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => _newChat(wide: wide),
            ),
            IdentityMenu(session: widget.session, onSettings: _openSettings),
          ],
        ),
      ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              children: [
                ...problems,
                if (conversations.isNotEmpty && _pushStopped)
                  _pushNotice(isOffer: false),
                // first: whoever just wrote waits for an answer
                if (conversations.isNotEmpty && problems.isEmpty && _offersPush)
                  _pushNotice(isOffer: true)
                else if (mayBeErased(widget.session) ||
                    conversations.isNotEmpty && widget.session.backupDue)
                  _Notice(
                    axis: widget.session.identityBackupDue
                        ? KeyAxis.identity
                        : KeyAxis.data,
                    text: mayBeErased(widget.session)
                        ? l10n.backupNoticeErasable
                        : widget.session.identityBackupDue
                        ? l10n.backupNotice
                        : holdsIdentityKey(widget.session)
                        ? l10n.ownKeyBackupNotice
                        : l10n.dataKeyBackupNotice,
                    action: l10n.backUp,
                    onAction: () => showBackupDialog(context, widget.session),
                  ),
                if (widget.updates?.offered case final update?)
                  _updateNotice(update),
              ],
            ),
          ),
          if (conversations.isNotEmpty || _query.isNotEmpty)
            PinnedHeaderSliver(
              child: ColoredBox(
                color: Theme.of(context).scaffoldBackgroundColor,
                child: _ClearOfNotch(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: CallbackShortcuts(
                    bindings: {
                      if (_query.isNotEmpty)
                        const SingleActivator(LogicalKeyboardKey.escape):
                            _clearSearch,
                    },
                    child: NamedByHint(
                      controller: _search,
                      hint: l10n.search,
                      child: TextField(
                        controller: _search,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          hintText: l10n.search,
                          isDense: true,
                          enabledBorder: quietFieldBorder,
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: _query.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: l10n.clearSearch,
                                  icon: const Icon(Icons.close),
                                  onPressed: _clearSearch,
                                ),
                        ),
                        onChanged: _searchFor,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (!query.isEmpty)
            _results(query, wide)
          else if (conversations.isNotEmpty)
            _rows(rows.length, (context, index) => rows[index]())
          else if (wide)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _Quiet(l10n.noConversations),
            )
          else
            SliverCenteredColumn(
              maxWidth: _Welcome.maxWidth,
              child: _Welcome(
                session: widget.session,
                wide: false,
                onNew: () => _newChat(wide: false),
                onNotes: () => _openNotes(wide: false),
              ),
            ),
        ],
      ),
    );
  }

  Widget _rows(int count, IndexedWidgetBuilder builder) => SliverSafeArea(
    top: false,
    left: false,
    right: false,
    sliver: SliverList.builder(itemCount: count, itemBuilder: builder),
  );

  bool get _pushStopped {
    final push = widget.push;
    return push != null &&
        push.isWanted(_chat.me) &&
        !push.isOn(_chat.me) &&
        !push.isSettling(_chat.me);
  }

  /// Whether the user has yet to say if they want the notifications.
  bool get _offersPush {
    final push = widget.push;
    return push != null &&
        !push.isWanted(_chat.me) &&
        !push.isDeclined(_chat.me);
  }

  /// Offers the notifications, or says that they stopped.
  Widget _pushNotice({required bool isOffer}) {
    final l10n = context.l10n;
    final push = widget.push!;
    return _Notice(
      axis: KeyAxis.identity,
      text: isOffer ? l10n.notificationsOffer : l10n.notificationsBroken,
      action: isOffer ? l10n.turnOn : l10n.tryAgain,
      onAction: () =>
          showNotificationsDialog(context, _chat, push, turnsOn: true),
      onDismiss: isOffer ? () => push.decline(_chat.me) : null,
    );
  }

  Widget _updateNotice(Update update) {
    final l10n = context.l10n;
    final download = update.download;
    return _Notice(
      axis: null,
      text: download == null
          ? l10n.updateReady
          : l10n.updateOut(update.version),
      action: download == null ? l10n.reload : l10n.download,
      onAction: download == null
          ? BrowserPage.reload
          : () => _download(download),
      onDismiss: widget.updates!.dismiss,
    );
  }

  Future<void> _download(Uri update) async {
    final (l10n, messenger) = (context.l10n, ScaffoldMessenger.of(context));
    if (await openLink(update)) return;
    messenger.showSnackBar(SnackBar(content: Text(l10n.linkNotOpened)));
  }

  Widget _requestList(List<Conversation> requests, bool wide) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) setState(() => _inRequests = false);
    },
    child: Scaffold(
      appBar: WindowHeader(
        child: AppBar(
          leading: BackButton(
            onPressed: () => setState(() => _inRequests = false),
          ),
          title: _ListTitle(context.l10n.requests),
          actions: [?_deleteRequests(requests)],
        ),
      ),
      body: ListView.builder(
        itemCount: requests.length,
        itemBuilder: (context, index) => _tile(requests[index], wide),
      ),
    ),
  );

  Widget _archiveList(List<Conversation> archived, bool wide) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) setState(() => _inArchive = false);
    },
    child: Scaffold(
      appBar: WindowHeader(
        child: AppBar(
          leading: BackButton(
            onPressed: () => setState(() => _inArchive = false),
          ),
          title: _ListTitle(context.l10n.archivedConversations),
        ),
      ),
      body: ListView.builder(
        itemCount: archived.length + 1,
        itemBuilder: (context, index) => index == 0
            ? _ClearOfNotch(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text(
                  context.l10n.archiveNote,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              )
            : _tile(archived[index - 1], wide),
      ),
    ),
  );

  Widget _tile(Conversation conversation, bool wide) => _ConversationTile(
    chat: _chat,
    profiles: _profiles,
    conversation: conversation,
    isListed: _isListedRequest(conversation),
    selected: wide && conversation.id == _openId,
    onTap: () => _open(conversation, wide: wide),
    onRemoved: () {
      if (conversation.id == _openId) setState(() => _openId = null);
    },
  );

  /// What the search found, as a sliver.
  Widget _results(SearchQuery query, bool wide) {
    final l10n = context.l10n;
    final results = search(
      _chat,
      query,
      namesOf: (pubkey) => _profiles.known(pubkey)?.names ?? const [],
      notesName: l10n.notesToYourself,
      older: _found,
    );
    if (results.isEmpty) {
      if (_searching != null) {
        return SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: CircularProgressIndicator(semanticsLabel: l10n.working),
          ),
        );
      }
      return SliverToBoxAdapter(
        child: _ClearOfNotch(
          padding: const EdgeInsets.all(24),
          child: Semantics(
            liveRegion: true,
            child: Text(
              l10n.nothingFound(_query.trim()),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      );
    }
    final SearchResults(:conversations, :messages, :person) = results;
    // each kind under its title, when it found something
    final conversationsFrom = person == null ? 0 : 2;
    final messagesFrom =
        conversationsFrom +
        (conversations.isEmpty ? 0 : conversations.length + 1);
    return _rows(messagesFrom + (messages.isEmpty ? 0 : messages.length + 1), (
      context,
      index,
    ) {
      if (index < conversationsFrom) {
        return index == 0
            ? _SectionTitle(l10n.newConversation)
            : _PersonTile(
                chat: _chat,
                profiles: _profiles,
                pubkey: person!,
                selected:
                    wide && conversationIdOf({_chat.me, person}) == _openId,
                onTap: () =>
                    _open(_chat.conversationWith({person}), wide: wide),
              );
      }
      if (index < messagesFrom) {
        return index == conversationsFrom
            ? _SectionTitle(l10n.conversations)
            : _tile(conversations[index - conversationsFrom - 1], wide);
      }
      if (index == messagesFrom) return _SectionTitle(l10n.messages);
      final message = messages[index - messagesFrom - 1];
      return _FoundMessage(
        chat: _chat,
        profiles: _profiles,
        message: message,
        query: query,
        selected: wide && message.id == _target?.id,
        onTap: () => _open(
          _chat.conversationById(message.conversationId)!,
          wide: wide,
          at: message,
        ),
      );
    });
  }
}

/// A conversation on a screen of its own, and what moves it next to the list.
typedef _OwnScreen = ({
  Route<void> route,
  String id,
  GlobalKey key,
  MessageTarget? target,
});

/// Shows at once what was on the screen already, and leaves as any other.
class _MovedRoute extends MaterialPageRoute<void> {
  _MovedRoute({required super.builder});

  @override
  Duration get transitionDuration => Duration.zero;
}

/// The title above a list, smaller where its column leaves too little room.
class _ListTitle extends StatelessWidget {
  final String text;

  const _ListTitle(this.text);

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: AlignmentDirectional.centerStart,
    child: Text(text),
  );
}

/// One of two columns. The keyboard and screen readers go through the whole of
/// it before the other, where they would follow the lines across both.
class _Column extends StatelessWidget {
  final Widget child;

  const _Column({required this.child});

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    explicitChildNodes: true,
    child: FocusTraversalGroup(child: child),
  );
}

/// Where what strangers wrote waits, above the other conversations.
class _RequestsTile extends StatelessWidget {
  final int count;
  final VoidCallback onTap;

  const _RequestsTile({required this.count, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      onTap: onTap,
      leading: CircleAvatar(
        backgroundColor: scheme.surfaceContainerHigh,
        foregroundColor: scheme.onSurfaceVariant,
        child: const Icon(Icons.person_add_alt),
      ),
      title: Text(
        context.l10n.messageRequests,
        style: const TextStyle(fontWeight: FontWeight.w500),
      ),
      subtitle: Text(context.l10n.requestCount(count)),
      trailing: const Icon(Icons.chevron_right),
    );
  }
}

/// Where the archived conversations wait, under the others.
class _ArchiveTile extends StatelessWidget {
  final int count;
  final VoidCallback onTap;

  const _ArchiveTile({required this.count, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      onTap: onTap,
      leading: CircleAvatar(
        backgroundColor: scheme.surfaceContainerHigh,
        foregroundColor: scheme.onSurfaceVariant,
        child: const Icon(Icons.archive_outlined),
      ),
      title: Text(
        context.l10n.archivedConversations,
        style: const TextStyle(fontWeight: FontWeight.w500),
      ),
      subtitle: Text(context.l10n.conversationCount(count)),
      trailing: const Icon(Icons.chevron_right),
    );
  }
}

/// Sides wide enough for the notch of a phone on its side, as those of the
/// [ListTile]s are.
class _ClearOfNotch extends StatelessWidget {
  final EdgeInsets padding;
  final Widget child;

  const _ClearOfNotch({required this.padding, required this.child});

  @override
  Widget build(BuildContext context) =>
      SafeArea(top: false, bottom: false, minimum: padding, child: child);
}

class _SectionTitle extends StatelessWidget {
  final String title;
  final Widget? action;

  const _SectionTitle(this.title, {this.action});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final action = this.action;
    final header = Semantics(
      header: true,
      child: Text(
        title,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
    if (action == null) {
      return _ClearOfNotch(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: header,
      );
    }
    return _ClearOfNotch(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
      child: Row(
        children: [
          Expanded(child: header),
          action,
        ],
      ),
    );
  }
}

TextStyle? _timeStyle(ThemeData theme) => theme.textTheme.labelSmall?.copyWith(
  color: theme.colorScheme.onSurfaceVariant,
);

/// Someone a search found by their npub, whom the user has yet to write to.
class _PersonTile extends StatelessWidget {
  final ChatService chat;
  final Profiles profiles;
  final String pubkey;
  final bool selected;
  final VoidCallback onTap;

  const _PersonTile({
    required this.chat,
    required this.profiles,
    required this.pubkey,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: profiles,
    builder: (context, _) => ListTile(
      selected: selected,
      onTap: onTap,
      leading: Avatar(chat: chat, profiles: profiles, pubkey: pubkey),
      title: ConversationTitle(
        chat: chat,
        profiles: profiles,
        others: [pubkey],
        style: const TextStyle(fontWeight: FontWeight.w500),
      ),
      // which stands for the name of someone who has none
      subtitle: pubkey == chat.me || profiles.known(pubkey)?.name == null
          ? null
          : Text(
              shortNpub(pubkey),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
    ),
  );
}

/// A message a search found, under the name of its conversation.
class _FoundMessage extends StatelessWidget {
  final ChatService chat;
  final Profiles profiles;
  final ChatMessage message;
  final SearchQuery query;
  final bool selected;
  final VoidCallback onTap;

  const _FoundMessage({
    required this.chat,
    required this.profiles,
    required this.message,
    required this.query,
    required this.selected,
    required this.onTap,
  });

  /// The text on one line, with the words found marked. It starts a little
  /// before the first of them when that one is too far in to show.
  List<InlineSpan> _excerpt(AppLocalizations l10n, TextStyle found) {
    final line = chat.textOf(message).replaceAll(RegExp(r'\s+'), ' ').trim();
    final first = query.rangesIn(line).firstOrNull?.$1 ?? 0;
    var from = 0;
    if (first > 24) {
      from = line.lastIndexOf(' ', first - 12) + 1;
      // a word too long to start from, as an address is
      if (first - from > 48) {
        from = first - 12;
        // not between the two halves of an emoji
        if (line.codeUnitAt(from) & 0xFC00 == 0xDC00) from--;
      }
    }
    final shown = line.substring(from);
    final spans = <InlineSpan>[
      if (message.sender == chat.me) TextSpan(text: l10n.ownMessagePreview('')),
      if (from > 0) const TextSpan(text: '...'),
    ];
    var at = 0;
    for (final (start, end) in query.rangesIn(shown)) {
      spans
        ..add(TextSpan(text: shown.substring(at, start)))
        ..add(TextSpan(text: shown.substring(start, end), style: found));
      at = end;
    }
    return spans..add(TextSpan(text: shown.substring(at)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final conversation = chat.conversationById(message.conversationId)!;
    final others = conversation.othersThan(chat.me).toList();
    return ListTile(
      selected: selected,
      onTap: onTap,
      leading: ConversationAvatar(
        chat: chat,
        profiles: profiles,
        conversationId: conversation.id,
        others: others,
      ),
      title: Row(
        children: [
          Expanded(
            child: ConversationTitle(
              chat: chat,
              profiles: profiles,
              others: others,
              subject: chat.subjectOf(conversation),
              style: const TextStyle(fontWeight: FontWeight.w500),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            formatTime(context, message.createdAt),
            style: _timeStyle(theme),
          ),
        ],
      ),
      subtitle: Text.rich(
        TextSpan(
          children: _excerpt(
            context.l10n,
            TextStyle(
              fontWeight: FontWeight.w700,
              color: theme.colorScheme.onSurface,
            ),
          ),
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
      ),
    );
  }
}

/// The npub of [pubkey] when someone else the user talks to alone goes by
/// the same name.
class _Homonym extends StatelessWidget {
  final ChatService chat;
  final Profiles profiles;
  final String pubkey;

  const _Homonym({
    required this.chat,
    required this.profiles,
    required this.pubkey,
  });

  bool get _isShared {
    final name = profiles.known(pubkey)?.name;
    if (name == null) return false;
    return chat.conversations.any((conversation) {
      final others = conversation.othersThan(chat.me);
      return others.length == 1 &&
          others.single != pubkey &&
          others.single != chat.me &&
          chat.subjectOf(conversation) == null &&
          profiles.known(others.single)?.name == name;
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: profiles,
    builder: (context, _) => !_isShared
        ? const SizedBox.shrink()
        : Text(
            shortNpub(pubkey),
            style: _timeStyle(Theme.of(context)),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
  );
}

class _ConversationTile extends StatelessWidget {
  final ChatService chat;
  final Profiles profiles;
  final Conversation conversation;

  /// Whether it is a request from someone on the allowlist.
  final bool isListed;
  final bool selected;
  final VoidCallback onTap;

  /// The user deleted the conversation.
  final VoidCallback onRemoved;

  const _ConversationTile({
    required this.chat,
    required this.profiles,
    required this.conversation,
    required this.isListed,
    required this.selected,
    required this.onTap,
    required this.onRemoved,
  });

  Future<void> _remove(BuildContext context) async {
    if (await confirmRemoveConversation(context, chat, conversation)) {
      onRemoved();
    }
  }

  /// Pin, mute, archive, name, report, block and delete without opening the
  /// conversation, which would mark it read.
  Future<void> _menu(BuildContext context, Offset at) async {
    final others = conversation.othersThan(chat.me);
    final l10n = context.l10n;
    final archived = chat.isArchived(conversation);
    final pinned = chat.isPinned(conversation);
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(
        at & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: [
        if (!chat.isRequest(conversation)) ...[
          if (!archived)
            MenuItem(
              enabled: chat.canWrite,
              value: () => chat.setPinned(conversation, !pinned),
              child: Text(pinned ? l10n.unpin : l10n.pin),
            ),
          muteAction(context, chat: chat, conversationId: conversation.id),
          MenuItem(
            enabled: chat.canWrite,
            value: () => chat.setArchived(conversation, !archived),
            child: Text(archived ? l10n.unarchive : l10n.archive),
          ),
        ],
        if (others.length > 1)
          ...groupActions(
            context,
            chat: chat,
            profiles: profiles,
            conversation: conversation,
          )
        // nobody to report in the notes to oneself
        else if (others.first != chat.me)
          ...accountActions(
            context,
            chat: chat,
            profiles: profiles,
            pubkey: others.first,
            onRemoved: onRemoved,
          ),
        MenuItem(
          enabled: chat.canWrite,
          value: () => _remove(context),
          destroys: true,
          child: Text(context.l10n.deleteConversation),
        ),
      ],
    );
    if (context.mounted) action?.call();
  }

  @override
  Widget build(BuildContext context) {
    void menuAtCenter() {
      final box = context.findRenderObject()! as RenderBox;
      _menu(context, box.localToGlobal(box.size.center(Offset.zero)));
    }

    final previewed =
        chat.lastOf(conversation) ?? chat.nextIn(conversation)?.message;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.contextMenu): menuAtCenter,
        const SingleActivator(LogicalKeyboardKey.f10, shift: true):
            menuAtCenter,
      },
      child: Semantics(
        onLongPress: menuAtCenter,
        onLongPressHint: context.l10n.showActions,
        child: GestureDetector(
          excludeFromSemantics: true,
          onLongPressStart: (details) => _menu(context, details.globalPosition),
          onSecondaryTapUp: (details) => _menu(context, details.globalPosition),
          child: MentionedNames(
            profiles: profiles,
            texts: [if (previewed != null) chat.textOf(previewed)],
            builder: (context, _) => _tile(context),
          ),
        ),
      ),
    );
  }

  Widget _tile(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final others = conversation.othersThan(chat.me).toList();
    final last = chat.lastOf(conversation);
    final waiting = chat.pendingFilesOf(conversation).lastOrNull;
    final next = chat.nextIn(conversation);
    final at = last?.createdAt ?? waiting?.createdAt ?? next?.at;
    final unread = chat.unreadOf(conversation);
    final draft = chat.draft(conversation.id);
    final subject = chat.subjectOf(conversation);
    final muted = chat.isMuted(conversation.id);
    final String preview;
    if (last == null) {
      preview = waiting != null
          ? l10n.ownMessagePreview(fileLabel(l10n, waiting.file))
          : next != null
          ? l10n.scheduledPreview(scheduledExcerpt(l10n, chat, profiles, next))
          : '';
    } else if (chat.isGroup(conversation) && last.onlyNames) {
      preview = last.subject!.isEmpty
          ? l10n.groupNameRemoved
          : l10n.groupNamed(last.subject!);
    } else {
      final file = last.file;
      final content = file == null
          ? wordsOf(l10n, chat.textOf(last), profiles.nameOf)
          : fileLabel(l10n, file);
      preview = last.sender == chat.me
          ? l10n.ownMessagePreview(content)
          : content;
    }
    return ListTile(
      selected: selected,
      onTap: onTap,
      leading: ConversationAvatar(
        chat: chat,
        profiles: profiles,
        conversationId: conversation.id,
        others: others,
      ),
      // the time and the count sit in the lines of text, which grow with the
      // text size where a trailing column would overflow
      title: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: ConversationTitle(
                        chat: chat,
                        profiles: profiles,
                        others: others,
                        subject: subject,
                        style: TextStyle(
                          fontWeight: unread > 0
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                    if (muted)
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: MutedMark(
                          chat: chat,
                          conversationId: conversation.id,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (at != null)
                Text(formatTime(context, at), style: _timeStyle(theme)),
            ],
          ),
          if (others.length == 1 && others.single != chat.me && subject == null)
            _Homonym(chat: chat, profiles: profiles, pubkey: others[0]),
          if (isListed)
            Text(
              chat.isGroup(conversation)
                  ? l10n.groupOnAllowlist
                  : l10n.onAllowlist,
              style: _timeStyle(theme),
            ),
        ],
      ),
      subtitle: Row(
        children: [
          Expanded(
            child: draft.isNotEmpty
                ? Text(
                    l10n.draftPreview(draft),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: theme.colorScheme.tertiary),
                  )
                : Text(
                    preview,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                  ),
          ),
          if (unread > 0) ...[
            const SizedBox(width: 8),
            Badge(
              label: Text('$unread', semanticsLabel: l10n.unreadCount(unread)),
              backgroundColor: muted
                  ? theme.colorScheme.outline
                  : theme.colorScheme.primary,
            ),
          ] else if (chat.isPinned(conversation) &&
              !chat.isArchived(conversation)) ...[
            const SizedBox(width: 8),
            Icon(
              Icons.push_pin_outlined,
              size: 16,
              semanticLabel: l10n.pinned,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ],
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  /// Null when no key is behind the notice.
  final KeyAxis? axis;
  final String text;
  final String action;

  /// Null while it runs.
  final VoidCallback? onAction;

  /// Explains the notice to who knows about keys and relays.
  final VoidCallback? onDetails;
  final VoidCallback? onDismiss;

  const _Notice({
    required this.axis,
    required this.text,
    required this.action,
    required this.onAction,
    this.onDetails,
    this.onDismiss,
  });

  /// What a text button keeps before its label.
  static const _buttonPadding = 12.0;

  @override
  Widget build(BuildContext context) {
    final axis = this.axis;
    final button = TextButton(onPressed: onAction, child: Text(action));
    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: _ClearOfNotch(
        padding: EdgeInsets.fromLTRB(18, 12, 8, onDetails == null ? 12 : 4),
        child: Row(
          crossAxisAlignment: onDetails == null
              ? CrossAxisAlignment.center
              : CrossAxisAlignment.start,
          children: [
            if (axis != null) ...[
              Padding(
                // in the middle of the first line of the text
                padding: EdgeInsets.only(top: onDetails == null ? 0 : 5),
                child: KeyMark(axis),
              ),
              const SizedBox(width: 14),
            ],
            if (onDetails == null) ...[
              Expanded(child: Text(text)),
              button,
            ] else
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(text),
                    Transform.translate(
                      offset: Offset(
                        Directionality.of(context) == TextDirection.ltr
                            ? -_buttonPadding
                            : _buttonPadding,
                        0,
                      ),
                      child: Wrap(
                        children: [
                          button,
                          TextButton(
                            style: TextButton.styleFrom(
                              foregroundColor: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                            onPressed: onDetails,
                            child: Text(context.l10n.details),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            if (onDismiss != null)
              IconButton(
                tooltip: context.l10n.dismiss,
                icon: const Icon(Icons.close, size: 20),
                onPressed: onDismiss,
              ),
          ],
        ),
      ),
    );
  }
}

/// A problem that iolite solves once the user asks. The notice goes away with
/// the problem.
class _RepairNotice extends StatefulWidget {
  final KeyAxis axis;
  final String text;
  final Future<void> Function() onRepair;
  final VoidCallback onDetails;

  const _RepairNotice({
    super.key,
    required this.axis,
    required this.text,
    required this.onRepair,
    required this.onDetails,
  });

  @override
  State<_RepairNotice> createState() => _RepairNoticeState();
}

class _RepairNoticeState extends State<_RepairNotice> {
  var _isBusy = false;
  String? _failure;

  Future<void> _repair() async {
    final l10n = context.l10n;
    setState(() {
      _isBusy = true;
      _failure = null;
    });
    try {
      await widget.onRepair();
    } on SignerRequestException catch (e) {
      _failure = l10n.signerDidNotAnswer('$e');
    } on Exception {
      _failure = l10n.repairFailed;
    }
    if (mounted) setState(() => _isBusy = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Semantics(
      liveRegion: _isBusy || _failure != null,
      child: _Notice(
        axis: widget.axis,
        text: _failure ?? widget.text,
        action: _isBusy ? l10n.repairing : l10n.repair,
        onAction: _isBusy ? null : _repair,
        onDetails: widget.onDetails,
      ),
    );
  }
}

/// How to be written to, and how to write first, for who has no conversation.
class _Welcome extends StatelessWidget {
  static const maxWidth = 320.0;

  final Session session;

  /// Whether it stands next to the list, which then says that it is empty,
  /// with the room to show the QR code at once.
  final bool wide;
  final VoidCallback onNew;
  final VoidCallback onNotes;

  const _Welcome({
    required this.session,
    required this.wide,
    required this.onNew,
    required this.onNotes,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final address = invitationOf(session.pubkey);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (session.profile case final editor?)
          NameOffer(editor: editor, profiles: session.services.profiles),
        if (wide) ...[
          Center(child: QrCodeView(data: address)),
          const SizedBox(height: 20),
        ] else ...[
          Semantics(
            header: true,
            child: Text(
              l10n.noConversations,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 8),
        ],
        Text(l10n.shareYourAddress, textAlign: TextAlign.center),
        const SizedBox(height: 16),
        CopyButton(text: address, label: l10n.copyYourAddress, prominent: true),
        const SizedBox(height: 8),
        if (!wide) ...[
          OutlinedButton.icon(
            icon: const Icon(Icons.qr_code, size: 18),
            label: Text(l10n.showQrCode),
            onPressed: () => showAddressDialog(context, session.pubkey),
          ),
          const SizedBox(height: 8),
        ],
        TextButton(onPressed: onNew, child: Text(l10n.writeToSomeone)),
        const SizedBox(height: 8),
        TextButton(onPressed: onNotes, child: Text(l10n.notesToYourself)),
      ],
    );
  }
}

/// What is not there, said in the middle of its place.
class _Quiet extends StatelessWidget {
  final String text;

  const _Quiet(this.text);

  @override
  Widget build(BuildContext context) => Center(
    child: Text(
      text,
      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
    ),
  );
}
