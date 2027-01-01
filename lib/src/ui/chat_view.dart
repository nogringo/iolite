import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart' show IterableExtension;
import 'package:desktop_drop/desktop_drop.dart';
import 'package:dostr_core/dostr_core.dart' show RelayUrl;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../calls/calls.dart';
import '../chat/chat_service.dart';
import '../chat/file_transfer.dart';
import '../chat/models.dart';
import '../chat/pending_file.dart';
import '../chat/scheduled.dart';
import '../chat/scheduler_client.dart';
import '../lightning_invoices.dart';
import '../link_previews.dart';
import '../links.dart';
import '../profiles.dart';
import '../storage/asked_files.dart';
import '../storage/local_file.dart';
import 'camera_photos.dart';
import 'chat_bars.dart';
import 'conversation_actions.dart';
import 'delivery_note.dart';
import 'edit_message_dialog.dart';
import 'emoji_choice.dart';
import 'file_widgets.dart';
import 'form_widgets.dart';
import 'forward_dialog.dart';
import 'given_file.dart';
import 'l10n.dart';
import 'link_text.dart';
import 'lost_files.dart';
import 'menu_item.dart';
import 'message_bubble.dart';
import 'message_menu.dart';
import 'message_times.dart';
import 'moderation.dart';
import 'pasted_files.dart';
import 'profile_widgets.dart';
import 'removal.dart';
import 'scheduled_messages.dart';
import 'scheduler_dialog.dart';
import 'theme.dart';
import 'voice_recorder.dart';
import 'window_header.dart';

/// A message a conversation opens at. Each tap on a search result makes
/// one, so the same message can be shown again.
class MessageTarget {
  final String id;
  final _TargetKind _kind;

  MessageTarget(this.id) : _kind = _TargetKind.found;
  MessageTarget._unread(this.id) : _kind = _TargetKind.unread;
  MessageTarget._held(this.id) : _kind = _TargetKind.held;
}

enum _TargetKind {
  /// One the user looked for.
  found,

  /// The first one the user has not read.
  unread,

  /// The latest one when others came under what the user reads.
  held,
}

class ChatView extends StatefulWidget {
  final ChatService chat;
  final Profiles profiles;
  final Conversation conversation;

  /// Whether it is a request from someone on the allowlist.
  final bool isListed;
  final bool showBack;

  /// Null to open at the latest message, or at the first unread one when they
  /// do not fit on the screen.
  final MessageTarget? target;

  /// The user deleted the conversation.
  final VoidCallback? onRemoved;
  final VoiceRecorder Function() newRecorder;

  /// Null to show no preview of the pages messages name.
  final LinkPreviews? linkPreviews;

  /// Opens another conversation: the one a message was forwarded to.
  final void Function(Conversation conversation)? onOpen;

  /// Null where the user cannot call.
  final Calls? calls;

  /// What waits to be sent from the start, or as soon as it comes.
  final GivenFiles? given;

  /// Above the field, once the user talks with the others.
  final Widget? nameOffer;

  const ChatView({
    super.key,
    required this.chat,
    required this.profiles,
    required this.conversation,
    this.isListed = false,
    this.showBack = false,
    this.target,
    this.onRemoved,
    this.newRecorder = VoiceRecorder.new,
    this.linkPreviews,
    this.onOpen,
    this.calls,
    this.given,
    this.nameOffer,
  });

  @override
  State<ChatView> createState() => _ChatViewState();
}

class _ChatViewState extends State<ChatView> {
  late final _input = TextEditingController(
    text: widget.chat.draft(widget.conversation.id),
  );
  final _focus = FocusNode();
  final _scroll = ScrollController();

  /// Another one each time the messages show from another place: the ones laid
  /// out for the place before would move the new one.
  var _fromTarget = GlobalKey();
  final _unreadLine = GlobalKey();
  MessageTarget? _target;

  /// The one the conversation goes to once it is read back that far.
  MessageTarget? _sought;

  /// The latest message of the last build.
  String? _newestBuilt;
  String? _newestAtOpen;
  String? _lastSentAtOpen;

  /// The [MessageHeader.order] of the latest message when the user last had it
  /// on the screen, or when the conversation opened.
  late int _seenTo;

  /// Where the user had read when the unread line was drawn, see
  /// [ChatService.readAt]. Null without a line.
  int? _lineAt;

  /// Not null while what was sent before the conversation showed may still come.
  _CatchUp? _catchUp;
  Timer? _caughtUp;
  late bool _isRequest;
  String? _error;

  /// The files that wait to be sent, in order.
  final _attachments = <Attachment>[];

  /// How many files are still to be copied before they wait there.
  int _coming = 0;

  /// Not null while the first of [_attachments] is being sent.
  FileTransfer? _transfer;

  /// Whether the user holds files over the conversation.
  bool _isDropping = false;

  late final _request = FilesRequest(_chat.store.asked);

  /// The message the next one answers, which stays with the draft.
  late ChatMessage? _replyTo = _chat.draftReply(_conversation.id);

  /// When the message the user took back to change it was to go out.
  DateTime? _scheduledAt;

  /// Not null while the microphone is open.
  VoiceRecorder? _recorder;
  bool _openingMicrophone = false;
  late final void Function() _stopPastedFiles;
  late final AppLifecycleListener _lifecycle;

  ChatService get _chat => widget.chat;
  Conversation get _conversation => widget.conversation;

  @override
  void initState() {
    super.initState();
    final messages = _chat.messagesOf(_conversation);
    _newestAtOpen = messages.lastOrNull?.id;
    _lastSentAtOpen = _lastSentIn(messages)?.id;
    _seenTo = _lastOrder;
    _isRequest = _chat.isRequest(_conversation);
    _chat.addListener(_onChat);
    if (widget.target == null) {
      _startCatchUp();
    } else {
      if (_chat.unreadOf(_conversation) > 0) {
        _lineAt = _chat.readAt(_conversation);
      }
      _goToTarget(widget.target);
    }
    _markRead();
    _lifecycle = AppLifecycleListener(
      onHide: _endCatchUp,
      onShow: _onShow,
      onResume: () async => _attach(await _request.lost()),
    );
    _findMessageRelays();
    _stopPastedFiles = listenForPastedFiles(
      accepts: () => _focus.hasFocus && _canAttach,
      onFiles: _attach,
    );
    if (widget.given case final given?) _attachLater(given);
    if (_conversation.messages.length < _screenful) {
      unawaited(_chat.readOlder(_conversation));
    }
  }

  static const _screenful = 20;

  /// Around the messages.
  static const _margin = 12.0;

  /// Less than the height of a message.
  static const _nearLatest = 32.0;

  static const _catchUpTime = Duration(minutes: 1);

  /// How far apart the bubbles of one sender still join.
  static const _joinTime = Duration(minutes: 5);

  /// The message under the unread line.
  String? get _firstUnread => switch (_lineAt) {
    final at? => _chat.firstUnreadOf(_conversation, readAt: at)?.id,
    null => null,
  };

  int get _lastOrder => _conversation.headers.lastOrNull?.order ?? 0;

  /// What comes while the app is out of sight stays unread.
  void _markRead() {
    switch (WidgetsBinding.instance.lifecycleState) {
      case AppLifecycleState.hidden ||
          AppLifecycleState.paused ||
          AppLifecycleState.detached:
        return;
      case AppLifecycleState.resumed || AppLifecycleState.inactive || null:
        _chat.markRead(_conversation);
        _catchUp?.marker = _chat.markerOf(_conversation);
    }
  }

  /// Whether the latest message was on the screen when it was last drawn.
  bool get _isAtLatest => _scroll.hasClients
      ? _scroll.position.extentBefore < _nearLatest
      : _sought == null;

  /// Whether a message that comes shows, see [_holdPlace] and [_WayBack].
  bool get _isFollowing =>
      _scroll.hasClients &&
      _scroll.position.extentBefore < (_target == null ? _nearLatest : 1);

  /// Whether the user did not move since the unread line was put at the top of
  /// the screen.
  bool get _isAtLine =>
      _target?._kind == _TargetKind.unread &&
      _scroll.hasClients &&
      _scroll.offset == 0;

  void _onShow() {
    // a line taken away above who reads further up would move what they read
    if (_isAtLatest || _lineAt == null) setState(_startCatchUp);
    _markRead();
  }

  void _endCatchUp() {
    _caughtUp?.cancel();
    _catchUp = null;
  }

  /// Called where a build follows.
  void _startCatchUp() {
    _endCatchUp();
    _catchUp = _CatchUp(
      readAt: _chat.readAt(_conversation),
      marker: _chat.markerOf(_conversation),
      at: max(DateTime.now().millisecondsSinceEpoch, _lastOrder),
    );
    _caughtUp = Timer(_catchUpTime, _endCatchUp);
    _drawLine();
  }

  /// Draws the line above what was sent before the conversation showed, and
  /// goes there unless the user reads something else. Called where a build
  /// follows.
  void _drawLine() {
    final catchUp = _catchUp;
    if (catchUp == null) return;
    final marker = _chat.markerOf(_conversation);
    // read up to there on another device
    if (marker > catchUp.marker) catchUp.readAt = max(catchUp.readAt, marker);
    catchUp.marker = marker;
    final readAt = _chat.readAt(
      _conversation,
      marker: catchUp.readAt,
      until: catchUp.at,
    );
    final headers = [
      for (final header in _chat.receivedAfter(readAt, _conversation))
        if (header.time <= catchUp.at) header,
    ];
    final missed = [for (final header in headers) header.id];
    if (listEquals(missed, catchUp.missed)) return;
    final isMore = missed.length > catchUp.missed.length;
    final leftLine =
        catchUp.missed.isNotEmpty &&
        _target?._kind == _TargetKind.unread &&
        !_isAtLine;
    catchUp.missed = missed;
    _lineAt = missed.isEmpty ? null : readAt;
    final first = _firstUnread;
    final target = first == null ? null : MessageTarget._unread(first);
    if (_isAtLine && isMore) {
      // the line tells of them already
      _seenTo = max(_seenTo, headers.first.order);
      if (first != _target!.id) _moveTo(target);
    } else if (_isAtLine || _isAtLatest && !leftLine) {
      _goToTarget(target);
    }
  }

  @override
  void didUpdateWidget(ChatView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.given case final given? when given != oldWidget.given) {
      _attachLater(given);
    }
    if (identical(widget.target, oldWidget.target)) return;
    _goToTarget(widget.target);
  }

  void _attachLater(GivenFiles given) =>
      WidgetsBinding.instance.addPostFrameCallback((_) => _attach(given));

  /// Shows [target], or the latest message when it is null. Called where a
  /// build follows.
  void _goToTarget(MessageTarget? target) {
    if (target != null && !_chat.isRead(target.id) && _chat.holds(target.id)) {
      _sought = target;
      unawaited(_seek(target));
      return;
    }
    _sought = null;
    _show(target);
  }

  void _show(MessageTarget? target) {
    if (target != null && target._kind == _TargetKind.unread) {
      _moveTo(null);
      _showUnread(target);
      return;
    }
    _moveTo(target);
    if (target != null) _fillAboveTarget();
  }

  void _moveTo(MessageTarget? target) {
    if (target == null) _seenTo = _lastOrder;
    if (target == null && _target == null && _isAtLatest) return;
    _target = target;
    _fromTarget = GlobalKey();
    _newestBuilt = null;
  }

  /// Keeps what the user reads further up where it is when some of [messages]
  /// came under it. Called before they are laid out.
  void _holdPlace(List<ChatMessage> messages) {
    final newest = _newestBuilt;
    _newestBuilt = messages.lastOrNull?.id;
    if (newest == null || newest == _newestBuilt) return;
    if (_target != null || !_scroll.hasClients || _isAtLatest) return;
    if (!messages.any((message) => message.id == newest)) return;
    _target = MessageTarget._held(newest);
    // the margin goes under those that came
    _scroll.position.correctBy(-_margin);
  }

  Future<void> _seek(MessageTarget target) async {
    await _chat.readBackTo(_conversation, target.id);
    if (!mounted || !identical(_sought, target)) return;
    setState(() {
      _sought = null;
      _show(target);
    });
  }

  @override
  void dispose() {
    _chat.removeListener(_onChat);
    _lifecycle.dispose();
    _endCatchUp();
    _stopPastedFiles();
    _recorder?.dispose();
    // what is being sent is discarded once it is
    if (_transfer == null) _attachments.toList().forEach(_letGo);
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// The target opens on the bottom line, with what came before it above.
  /// Where that does not fill the screen, what came after does.
  void _fillAboveTarget() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || !_scroll.hasClients) return;
    final shown = _fromTarget.currentContext?.findRenderObject();
    final extent = shown is RenderSliver ? shown.geometry?.scrollExtent : null;
    if (extent == null) return;
    final position = _scroll.position;
    final empty = position.viewportDimension - extent;
    if (empty > 0) _scroll.jumpTo(max(position.minScrollExtent, -empty));
  });

  /// Goes to [target] unless the line above it already shows, with the latest
  /// message on the bottom line.
  void _showUnread(MessageTarget target) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients || _target != null) return;
        final line = _unreadLine.currentContext?.findRenderObject();
        if (line != null) {
          final viewport = RenderAbstractViewport.of(line);
          final atTop = viewport.getOffsetToReveal(line, 1).offset;
          if (atTop <= _scroll.offset) return;
        }
        setState(() => _moveTo(target));
      });

  void _goTo(ChatMessage message) =>
      setState(() => _goToTarget(MessageTarget(message.id)));

  /// Back to the latest message, where what the user sends shows.
  void _showLatest() {
    _endCatchUp();
    if (_target != null || !_isAtLatest) setState(() => _goToTarget(null));
  }

  void _backToLatest() {
    final position = _scroll.position;
    // scrolling lays out every message on the way
    final isFar = position.extentBefore > 5 * position.viewportDimension;
    if (_target != null || isFar || MediaQuery.disableAnimationsOf(context)) {
      _showLatest();
      return;
    }
    _endCatchUp();
    unawaited(
      _scroll.animateTo(
        position.minScrollExtent,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      ),
    );
  }

  void _onLatestReached() {
    if (_seenTo != _lastOrder) setState(() => _seenTo = _lastOrder);
  }

  void _onChat() {
    if (!mounted) return;
    _drawLine();
    _markRead();
    final wasRequest = _isRequest;
    _isRequest = _chat.isRequest(_conversation);
    // accepted or answered: the relays they name may be asked from now on
    if (wasRequest && !_isRequest) _findMessageRelays();
    // a draft written on another device, while nothing is typed here
    final draft = _chat.draft(_conversation.id);
    if (!_focus.hasFocus && _input.text != draft) _input.text = draft;
    // edited, deleted, expired or blocked while the answer was typed
    final isStale =
        _replyTo != null && !_chat.messagesOf(_conversation).contains(_replyTo);
    if (!_focus.hasFocus || isStale) {
      _replyTo = _chat.draftReply(_conversation.id);
    }
    setState(() {});
  }

  /// Has the next message answer [message], or nothing when it is null. Called
  /// where a build follows.
  void _answer(ChatMessage? message) {
    _replyTo = message;
    _chat.setDraftReply(_conversation.id, message);
  }

  void _replyingTo(ChatMessage? message) {
    setState(() => _answer(message));
    if (message != null) _focus.requestFocus();
  }

  /// Whether files may join those that wait to be sent.
  bool get _canAttach =>
      _chat.canWrite &&
      _transfer == null &&
      _recorder == null &&
      !_chat.everyoneBlocked(_conversation);

  int get _room => kMaxAttachments - _attachments.length - _coming;

  /// Takes [attachment] away from those that wait. Called where a build follows.
  void _letGo(Attachment attachment) {
    _attachments.remove(attachment);
    unawaited(attachment.file.discard());
  }

  /// [setState], for what may end once the user left the conversation.
  void _update(VoidCallback change) => mounted ? setState(change) : change();

  /// Puts [text] in the message field, under what is typed there.
  void _addText(String text) {
    final typed = _input.text;
    final all = typed.trim().isEmpty ? text : '$typed\n$text';
    _input.value = TextEditingValue(
      text: all,
      selection: TextSelection.collapsed(offset: all.length),
    );
    _chat.setDraft(_conversation.id, all);
    _focus.requestFocus();
  }

  /// Has the files of [given] wait to be sent, after those that do, and says why
  /// the others do not.
  Future<void> _attach(GivenFiles given) async {
    final files = given.files;
    if (mounted && _chat.canWrite && given.text.isNotEmpty) {
      _addText(given.text);
    }
    if (!mounted || !_canAttach || files.isEmpty) return given.discard();
    final l10n = context.l10n;
    final taken = files.take(max(0, _room)).toList();
    final problems = <String>[];
    setState(() {
      _coming += taken.length;
      _error = null;
    });
    for (final file in taken) {
      if (!mounted) break;
      Attachment? attachment;
      try {
        attachment = await attachmentOf(file.name, await file.copy());
      } catch (e) {
        // what a browser throws is no Exception
        final problem = givenFileProblemText(l10n, e);
        problems.add(
          files.length == 1 ? problem : l10n.problemOfFile(file.name, problem),
        );
      }
      if (!mounted) {
        unawaited(attachment?.file.discard());
        break;
      }
      setState(() {
        _coming--;
        if (attachment != null) _attachments.add(attachment);
      });
    }
    await given.discard();
    if (!mounted) return;
    if (taken.length < files.length) {
      problems.add(l10n.tooManyFiles(kMaxAttachments));
    }
    if (problems.isNotEmpty) setState(() => _error = problems.join('\n'));
    _focus.requestFocus();
  }

  /// Has the user give files with [source], a screen of the system.
  Future<void> _pick(Future<GivenFiles> Function() source) async {
    final l10n = context.l10n;
    setState(
      () => _error = _room > 0 ? null : l10n.tooManyFiles(kMaxAttachments),
    );
    if (_room <= 0) return;
    try {
      await _attach(
        await _request.ask(
          source,
          purpose: ForConversation(_conversation.othersThan(_chat.me)),
        ),
      );
    } on Exception catch (e) {
      if (mounted) setState(() => _error = givenFileProblemText(l10n, e));
    }
  }

  /// False when the clipboard holds no file.
  Future<bool> _paste() async {
    if (!_canAttach) return false;
    final given = await clipboardFiles();
    if (given.files.isEmpty) return false;
    await _attach(given);
    return true;
  }

  /// Whether files dropped here join those that wait, which nothing covers.
  bool get _takesDrops =>
      _canAttach &&
      !_openingMicrophone &&
      (ModalRoute.isCurrentOf(context) ?? true) &&
      // false under the screen of a call
      _focus.canRequestFocus;

  Future<void> _drop(DropDoneDetails details) async {
    final given = await droppedFiles(details.files);
    if (!mounted || !_takesDrops) return given.discard();
    await _attach(given);
  }

  /// Sends the files that wait, one message each. The first answers the message
  /// the user picked. One that does not go out stays with those after it, and
  /// says why unless the user stopped it. Gives whether they all went out.
  Future<bool> _sendFiles(AppLocalizations l10n) async {
    final chat = _chat;
    final others = _conversation.othersThan(chat.me);
    while (_attachments.isNotEmpty) {
      final attachment = _attachments.first;
      final replyTo = _replyTo;
      final transfer = FileTransfer();
      _update(() => _transfer = transfer);
      var isSent = false;
      String? error;
      try {
        await chat.sendFile(
          others,
          attachment.file,
          mimeType: attachment.mimeType,
          width: attachment.width,
          height: attachment.height,
          replyTo: replyTo,
          transfer: transfer,
          hasLeft: () => !mounted,
        );
        isSent = true;
      } on ChatFileException catch (e) {
        if (e.problem != ChatFileProblem.stopped) {
          error = fileProblemText(l10n, e.problem, e.details);
        }
      } on Exception catch (e) {
        error = l10n.notSent('$e');
      }
      if (error != null && _attachments.length > 1) {
        error = l10n.problemOfFile(attachment.name, error);
      }
      _update(() {
        _transfer = null;
        _error = error;
        if (isSent && _replyTo?.id == replyTo?.id) _answer(null);
        // nobody is there to send it again
        if (isSent || !mounted) _letGo(attachment);
      });
      if (!isSent && mounted) return false;
      if (chat.isClosing) {
        _attachments.toList().forEach(_letGo);
        return false;
      }
    }
    return true;
  }

  bool get _isEmpty => _attachments.isEmpty && _input.text.trim().isEmpty;

  /// Whether files are being sent, or copied to be.
  bool get _isBusy => _transfer != null || _coming > 0;

  Future<void> _send() async {
    if (_isBusy || !_chat.canReach(_conversation)) return;
    if (_isEmpty) return;
    final l10n = context.l10n;
    setState(() => _error = null);
    if (_attachments.isNotEmpty) _showLatest();
    if (!await _sendFiles(l10n) || !mounted) return;
    final text = _input.text.trim();
    if (text.isEmpty) return;
    // a file sent just before already carried the answer
    final replyTo = _replyTo;
    _input.clear();
    _chat.setDraft(_conversation.id, '');
    _showLatest();
    setState(() {
      _answer(null);
      _scheduledAt = null;
    });
    try {
      await _chat.send(
        _conversation.othersThan(_chat.me),
        text,
        replyTo: replyTo,
      );
    } on Exception catch (e) {
      if (_chat.isClosing) return;
      // unless the user wrote something else meanwhile
      if (_chat.draft(_conversation.id).isEmpty) {
        _chat.setDraft(_conversation.id, text);
        _answer(replyTo);
      }
      if (!mounted) return;
      _input.text = _chat.draft(_conversation.id);
      setState(() => _error = l10n.notSent('$e'));
    }
  }

  Future<void> _schedule() => showDialog<void>(
    context: context,
    builder: (_) => ScheduleDialog(
      chat: _chat,
      conversation: _conversation,
      hasFile: _attachments.isNotEmpty,
      at: _scheduledAt,
      onSchedule: _scheduleAt,
    ),
  );

  /// The first second from [at] on when nothing goes out here yet: two messages
  /// of the same second are in no order.
  DateTime _freeFrom(DateTime at) {
    final taken = {
      for (final entry in _chat.scheduledIn(_conversation)) entry.at,
    };
    while (taken.contains(at.millisecondsSinceEpoch ~/ 1000)) {
      at = at.add(const Duration(seconds: 1));
    }
    return at;
  }

  /// Leaves with the schedulers the files that wait, then what is typed. Each
  /// leaves the composer once it did.
  Future<void> _scheduleAt(DateTime at, FileTransfer transfer) async {
    final l10n = context.l10n;
    final missing = <Scheduler>{};
    final others = _conversation.othersThan(_chat.me);
    setState(() => _error = null);
    while (_attachments.isNotEmpty) {
      final attachment = _attachments.first;
      at = _freeFrom(at);
      setState(() => _transfer = transfer);
      try {
        missing.addAll(
          await _chat.scheduleFile(
            others,
            attachment.file,
            mimeType: attachment.mimeType,
            width: attachment.width,
            height: attachment.height,
            at: at,
            replyTo: _replyTo,
            transfer: transfer,
          ),
        );
      } finally {
        _update(() => _transfer = null);
        if (!mounted) _attachments.toList().forEach(_letGo);
      }
      _answer(null);
      if (!mounted) return;
      setState(() => _letGo(attachment));
    }
    final text = _input.text.trim();
    if (text.isNotEmpty) {
      missing.addAll(
        await _chat.schedule(
          others,
          text,
          at: _freeFrom(at),
          replyTo: _replyTo,
        ),
      );
      _chat.setDraft(_conversation.id, '');
      _answer(null);
      if (!mounted) return;
      _input.clear();
    }
    setState(() {
      _scheduledAt = null;
      if (missing.isNotEmpty) {
        _error = l10n.scheduledWithout(
          missing.length,
          schedulerNames(_chat, missing),
        );
      }
    });
  }

  /// Takes [entry] back, and what it says to the composer, where it is
  /// changed.
  Future<void> _editScheduled(ScheduledMessage entry) async {
    final l10n = context.l10n;
    final message = entry.message;
    final file = message.file;
    setState(() => _error = null);
    Attachment? attachment;
    if (file != null) {
      try {
        // the servers drop it with the message
        attachment = Attachment(
          name: fileLabel(l10n, file),
          file: await (await _chat.openFile(message)).copy(),
          mimeType: file.mimeType,
          width: file.width,
          height: file.height,
        );
      } on ChatFileException catch (e) {
        if (!mounted) return;
        return setState(
          () => _error = fileProblemText(l10n, e.problem, e.details),
        );
      } on LocalFileException catch (e) {
        if (!mounted) return;
        return setState(() => _error = l10n.fileNotWritten(e.details));
      }
    }
    final inTime = await _chat.scheduled.withdraw(
      entry.id,
      toDraft: file == null,
    );
    if (!mounted || !inTime) unawaited(attachment?.file.discard());
    if (!mounted) return;
    if (!inTime) return setState(() => _error = l10n.scheduleTooLate);
    _input.text = _chat.draft(_conversation.id);
    setState(() {
      if (attachment != null) _attachments.add(attachment);
      _answer(_replyTo ?? _chat.repliedTo(message));
      _scheduledAt = DateTime.fromMillisecondsSinceEpoch(entry.at * 1000);
    });
    _focus.requestFocus();
  }

  Future<void> _deleteScheduled(ScheduledMessage entry) async {
    final l10n = context.l10n;
    setState(() => _error = null);
    final inTime = await _chat.scheduled.withdraw(entry.id);
    if (mounted && !inTime) setState(() => _error = l10n.scheduleTooLate);
  }

  Future<void> _sendAgain(ChatMessage message) =>
      _trySending(() => _chat.sendAgain(message));

  Future<void> _trySending(Future<void> Function() send) async {
    final l10n = context.l10n;
    setState(() => _error = null);
    try {
      await send();
    } on Exception catch (e) {
      if (mounted) setState(() => _error = l10n.notSent('$e'));
    }
  }

  Future<void> _identify(
    ChatMessage message,
    Map<String, Set<RelayUrl>> relays,
  ) async {
    final agrees = await showDialog<bool>(
      context: context,
      builder: (_) =>
          IdentifyDialog(relays: {for (final some in relays.values) ...some}),
    );
    if (agrees != true || !mounted) return;
    await _trySending(() => _chat.sendOpenly(message, relays));
  }

  Future<void> _delete(ChatMessage message) async {
    final l10n = context.l10n;
    final isNote = message.isNote;
    final delete = await showDialog<Future<void> Function()>(
      context: context,
      builder: (context) {
        void pick(Future<void> Function() delete) =>
            Navigator.of(context).pop(delete);
        return AlertDialog(
          title: Text(l10n.deleteMessageTitle),
          content: SizedBox(
            width: 420,
            child: Text(isNote ? l10n.deleteNoteBody : l10n.deleteMessageBody),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.cancel),
            ),
            if (!isNote)
              TextButton(
                onPressed: () => pick(() => _chat.removeMessages([message.id])),
                child: Text(l10n.deleteForMe),
              ),
            FilledButton(
              onPressed: () => pick(() => _chat.deleteMessage(message)),
              child: Text(isNote ? l10n.delete : l10n.deleteForEveryone),
            ),
          ],
        );
      },
    );
    if (delete == null || !mounted) return;
    setState(() => _error = null);
    try {
      await delete();
    } on Exception catch (e) {
      if (mounted) setState(() => _error = l10n.notDeleted('$e'));
    }
  }

  void _accept() => _chat.accept(_conversation);

  void _findMessageRelays() =>
      unawaited(_chat.findMessageRelays(_conversation.othersThan(_chat.me)));

  Future<void> _removeConversation() async {
    final removed = await confirmRemoveConversation(
      context,
      _chat,
      _conversation,
    );
    if (removed) _onRemoved();
  }

  void _onRemoved() {
    if (mounted) widget.onRemoved?.call();
  }

  Future<void> _openLink(Uri uri) async {
    final isNostr = uri.isScheme('nostr');
    final person = isNostr ? pubkeyIn(uri.path) : inviterIn(uri);
    if ((person, widget.onOpen) case (final pubkey?, final onOpen?)) {
      return onOpen(_chat.conversationWith({pubkey}));
    }
    final l10n = context.l10n;
    final opened = await (isNostr ? openPost : openLink)(uri);
    if (mounted) setState(() => _error = opened ? null : l10n.linkNotOpened);
  }

  Future<void> _pay(LightningInvoice invoice) async {
    final l10n = context.l10n;
    final opened = await openInApp(Uri.parse('lightning:${invoice.encoded}'));
    if (mounted) setState(() => _error = opened ? null : l10n.noWalletOpened);
  }

  Future<void> _record() async {
    final l10n = context.l10n;
    final recorder = widget.newRecorder();
    setState(() {
      _openingMicrophone = true;
      _error = null;
    });
    String? error;
    try {
      if (!await recorder.start()) error = l10n.microphoneRefused;
    } catch (_) {
      error = l10n.notRecorded;
    }
    if (error != null || !mounted) unawaited(recorder.dispose());
    if (!mounted) return;
    setState(() {
      _openingMicrophone = false;
      _error = error;
      if (error == null) _recorder = recorder;
    });
  }

  void _discardRecording() {
    unawaited(_recorder?.dispose());
    setState(() => _recorder = null);
  }

  /// Makes what was recorded the file that waits to be sent, and sends it
  /// unless the user still has to say so.
  Future<void> _stopRecording({bool send = true}) async {
    final l10n = context.l10n;
    final recorder = _recorder;
    if (recorder == null) return;
    setState(() => _recorder = null);
    Attachment? attachment;
    try {
      if (await recorder.stop() case final recording?) {
        attachment = Attachment(
          name: l10n.voiceMessage,
          file: await LocalFile.of(recording.bytes),
          mimeType: recording.mimeType,
        );
      }
    } catch (_) {
      // it says that nothing was recorded
    }
    unawaited(recorder.dispose());
    if (!mounted) {
      unawaited(attachment?.file.discard());
      return;
    }
    setState(() {
      if (attachment == null) {
        _error = l10n.notRecorded;
      } else {
        _attachments.add(attachment);
      }
    });
    if (attachment != null && send) await _send();
  }

  Future<void> _forward(ChatMessage message) async {
    final to = await showForwardDialog(
      context,
      chat: _chat,
      profiles: widget.profiles,
      message: message,
    );
    if (to != null && mounted) widget.onOpen?.call(to);
  }

  Future<void> _react(ChatMessage message, String emoji) async {
    final l10n = context.l10n;
    setState(() => _error = null);
    try {
      await _chat.toggleReaction(message, emoji);
    } on Exception catch (e) {
      if (mounted) setState(() => _error = l10n.notSent('$e'));
    }
  }

  @override
  Widget build(BuildContext context) => _withDrops(_screen(context));

  ChatMessage? _lastSentIn(List<ChatMessage> messages) =>
      messages.lastWhereOrNull((message) => message.sender == _chat.me);

  Widget _screen(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final others = _conversation.othersThan(_chat.me).toList();
    final messages = _chat.messagesOf(_conversation);
    _holdPlace(messages);
    if (_isFollowing) _seenTo = _lastOrder;
    final lastSent = _lastSentIn(messages)?.id;
    final isGroup = others.length > 1;
    final renames = isGroup
        ? _renamesIn(messages, after: _chat.subjectBefore(_conversation))
        : const <String>{};
    // the server of an image learns who reads it, so one from a stranger waits
    final accepted = _chat.isAccepted(_conversation);
    final pending = [
      for (final file in _chat.pendingFilesOf(_conversation))
        // the one of this composer shows there
        if (_transfer == null || !identical(file.transfer, _transfer)) file,
    ];
    final scheduled = _chat.scheduledIn(_conversation);
    bool hasBubble(ChatMessage message) => !(isGroup && message.onlyNames);
    // a message from a clock behind draws no line for a day gone by
    final startsDay = <int>{};
    DateTime? day;
    for (final (at, message) in messages.indexed) {
      final its = DateUtils.dateOnly(dateOf(message.createdAt));
      if (day != null && !its.isAfter(day)) continue;
      startsDay.add(at);
      day = its;
    }
    final blocked = _chat.everyoneBlocked(_conversation);
    final canSend = _chat.canWrite && _chat.canReach(_conversation);
    final timer = _chat.disappearAfter(_conversation.id);
    void pickTimer() => pickDisappearAfter(context, _chat, _conversation.id);
    int indexOfKey(Key key) {
      final id = (key as ValueKey<String>).value;
      return messages.indexWhere((message) => message.id == id);
    }

    // the messages up to the target, and those after it, which wait under
    // the screen
    final target = _target == null
        ? -1
        : messages.indexWhere((message) => message.id == _target!.id);
    // the unread line goes to the top of the screen, a message that was looked
    // for to the bottom
    final isAtUnread = target >= 0 && _target!._kind == _TargetKind.unread;
    final upTo = target < 0
        ? messages.length
        : isAtUnread
        ? target
        : target + 1;
    final after = messages.length - upTo;
    final firstUnread = _firstUnread;
    Widget item(int at) {
      if (at < _screenful) unawaited(_chat.readOlder(_conversation));
      final message = messages[at];
      final isDayStart = startsDay.contains(at);
      final isFirstUnread = message.id == firstUnread;
      final previous = at == 0 ? null : messages[at - 1];
      // a bubble under a line or a new name starts over, and so does one that
      // comes long after
      final startsGroup =
          previous == null ||
          isDayStart ||
          isFirstUnread ||
          !hasBubble(previous) ||
          previous.sender != message.sender ||
          (message.createdAt - previous.createdAt).abs() >= _joinTime.inSeconds;
      final mine = message.sender == _chat.me;
      // one that came in while the conversation is open
      final announce =
          at == messages.length - 1 && !mine && message.id != _newestAtOpen;
      return Column(
        key: ValueKey(message.id),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isFirstUnread)
            Padding(
              key: _unreadLine,
              padding: messageMargin,
              child: const _UnreadLine(),
            ),
          if (isDayStart)
            Padding(padding: messageMargin, child: _DayLine(message.createdAt)),
          if (renames.contains(message.id))
            Padding(
              padding: messageMargin,
              child: _Renamed(
                message: message,
                mine: mine,
                announce: announce,
                profiles: widget.profiles,
              ),
            ),
          if (hasBubble(message))
            MessageBubble(
              message: message,
              mine: mine,
              showSender: isGroup && !mine && startsGroup,
              startsGroup: startsGroup,
              announce: announce,
              found: at == target && _target!._kind == _TargetKind.found,
              loadsImage: mine || accepted,
              previews: mine || accepted ? widget.linkPreviews : null,
              reactions: _chat.reactionsOf(message),
              answered: _chat.repliedTo(message),
              edited: _chat.isEdited(message),
              onReact: canSend ? (emoji) => _react(message, emoji) : null,
              onReply: _chat.canWrite ? () => _replyingTo(message) : null,
              onForward: _chat.canWrite && _chat.canForward(message)
                  ? () => _forward(message)
                  : null,
              onShowAnswered: _goTo,
              onOpenLink: _openLink,
              onPay: mine ? null : _pay,
              isGroup: isGroup,
              onEdit: mine && canSend && message.rumor.kind == kChatMessageKind
                  ? () => showDialog<void>(
                      context: context,
                      builder: (_) =>
                          EditMessageDialog(chat: _chat, message: message),
                    )
                  : null,
              onDelete: !_chat.canWrite
                  ? null
                  : mine
                  ? () => _delete(message)
                  : () => confirmRemoveMessage(context, _chat, message),
              chat: _chat,
              profiles: widget.profiles,
            ),
          if (mine)
            Padding(
              padding: messageMargin,
              child: DeliveryNote(
                message: message,
                isLast: message.id == lastSent,
                announce: message.id != _lastSentAtOpen,
                chat: _chat,
                profiles: widget.profiles,
                onTryAgain: () => _sendAgain(message),
                onIdentify: (relays) => _identify(message, relays),
              ),
            ),
        ],
      );
    }

    // around buttons of 40, as in the app bars
    final headerGap = (headerHeight - 40) / 2;
    return Column(
      children: [
        WindowHeader(
          child: SafeArea(
            top: false,
            bottom: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(8, headerGap, 16, headerGap),
              child: Row(
                children: [
                  if (widget.showBack) ...const [
                    BackButton(),
                    SizedBox(width: 4),
                  ] else
                    const SizedBox(width: 8),
                  ConversationAvatar(
                    chat: _chat,
                    profiles: widget.profiles,
                    conversationId: _conversation.id,
                    others: others,
                    radius: 16,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          header: true,
                          child: ConversationTitle(
                            chat: _chat,
                            profiles: widget.profiles,
                            others: others,
                            subject: _chat.subjectOf(_conversation),
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        if (!isGroup && _chat.isRequest(_conversation))
                          _NpubUnderName(
                            profiles: widget.profiles,
                            pubkey: others.first,
                          ),
                      ],
                    ),
                  ),
                  if (_chat.isMuted(_conversation.id))
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: MutedMark(
                        chat: _chat,
                        conversationId: _conversation.id,
                        size: 20,
                      ),
                    ),
                  if (timer > 0)
                    IconButton(
                      tooltip: l10n.disappearingMessagesOn(
                        formatTimer(l10n, timer),
                      ),
                      icon: const Icon(Icons.timer_outlined),
                      onPressed: _chat.canWrite ? pickTimer : null,
                    ),
                  if (widget.calls case final calls?
                      when !isGroup &&
                          others.first != _chat.me &&
                          Calls.mayRing(_chat, others.first))
                    _CallButton(
                      calls: calls,
                      // a call goes to the message relays they announce alone
                      enabled:
                          _chat.canReach(_conversation) &&
                          _chat.unannouncedIn(_conversation).isEmpty,
                      onCall: (isVideo) => unawaited(
                        calls.start(_chat, others.first, isVideo: isVideo),
                      ),
                    ),
                  PopupMenuButton<VoidCallback>(
                    tooltip: l10n.conversationActions,
                    onSelected: (action) => action(),
                    itemBuilder: (context) => [
                      MenuItem(
                        enabled: _chat.canWrite,
                        value: pickTimer,
                        child: Text(l10n.disappearingMessages),
                      ),
                      if (!_chat.isRequest(_conversation))
                        muteAction(
                          context,
                          chat: _chat,
                          conversationId: _conversation.id,
                        ),
                      if (isGroup)
                        ...groupActions(
                          context,
                          chat: _chat,
                          profiles: widget.profiles,
                          conversation: _conversation,
                        )
                      else if (others.first != _chat.me)
                        ...accountActions(
                          context,
                          chat: _chat,
                          profiles: widget.profiles,
                          pubkey: others.first,
                          onRemoved: _onRemoved,
                        ),
                      if (messages.isNotEmpty ||
                          pending.isNotEmpty ||
                          scheduled.isNotEmpty)
                        MenuItem(
                          enabled: _chat.canWrite,
                          value: _removeConversation,
                          destroys: true,
                          child: Text(l10n.deleteConversation),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _sought != null
              ? Center(
                  child: CircularProgressIndicator(
                    semanticsLabel: l10n.loading,
                  ),
                )
              : messages.isEmpty
              ? Center(
                  child: Text(
                    l10n.noMessages,
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                  ),
                )
              : _WayBack(
                  // a new position, at the target or at the latest message
                  key: ObjectKey(_fromTarget),
                  scroll: _scroll,
                  isAway: after > 0,
                  missed: _chat.receivedAfter(_seenTo, _conversation).length,
                  onBack: _backToLatest,
                  onLatestReached: _onLatestReached,
                  child: CustomScrollView(
                    controller: _scroll,
                    reverse: true,
                    center: _fromTarget,
                    anchor: isAtUnread ? 1 : 0,
                    slivers: [
                      SliverPadding(
                        padding: EdgeInsets.only(
                          bottom: after > 0 ? _margin : 0,
                        ),
                        sliver: SliverList.builder(
                          itemCount: after,
                          findChildIndexCallback: (key) {
                            final at = indexOfKey(key);
                            return at < upTo ? null : at - upTo;
                          },
                          itemBuilder: (_, index) => item(upTo + index),
                        ),
                      ),
                      SliverPadding(
                        key: _fromTarget,
                        padding: EdgeInsets.only(
                          top: _margin,
                          bottom: after > 0 ? 0 : _margin,
                        ),
                        sliver: SliverList.builder(
                          itemCount: upTo,
                          // an image keeps its state when a message comes
                          // under it
                          findChildIndexCallback: (key) {
                            final at = indexOfKey(key);
                            return at < 0 || at >= upTo ? null : upTo - 1 - at;
                          },
                          itemBuilder: (_, index) => item(upTo - 1 - index),
                        ),
                      ),
                    ],
                  ),
                ),
        ),
        if (pending.isNotEmpty) _pendingFiles(pending),
        if (scheduled.isNotEmpty)
          ScheduledBar(
            chat: _chat,
            profiles: widget.profiles,
            entries: scheduled,
            onTap: () => showDialog<void>(
              context: context,
              builder: (_) => ScheduledDialog(
                chat: _chat,
                profiles: widget.profiles,
                conversation: _conversation,
                onEdit: (entry) =>
                    entry.message.file != null && (_isBusy || _room <= 0)
                    ? null
                    : () => _editScheduled(entry),
                onDelete: _deleteScheduled,
              ),
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ErrorText(_error!),
          ),
        if (!blocked && _chat.isRequest(_conversation))
          RequestBar(
            text: isGroup ? l10n.requestFromGroup : l10n.requestFromPerson,
            reputation: !widget.isListed
                ? null
                : isGroup
                ? l10n.groupOnAllowlist
                : l10n.onAllowlist,
            onDelete: _chat.canWrite ? _removeConversation : null,
            onBlock: isGroup || !_chat.canWrite
                ? null
                : () => blockAccount(
                    context,
                    chat: _chat,
                    pubkey: others.first,
                    onRemoved: _onRemoved,
                  ),
            onAccept: _chat.canWrite ? _accept : null,
          ),
        if (blocked)
          ComposerBar(
            text: Text(isGroup ? l10n.everyMemberBlocked : l10n.accountBlocked),
            action: isGroup || !_chat.canWrite
                ? null
                : TextButton(
                    onPressed: () => _chat.setBlocked(others.first, false),
                    child: Text(l10n.unblock),
                  ),
          )
        else ...[
          if (_chat.unreachableIn(_conversation) case final unreachable
              when unreachable.isNotEmpty)
            UnreachableBar(
              profiles: widget.profiles,
              pubkeys: unreachable,
              isGroup: isGroup,
              isEveryone: unreachable.length == others.length,
              onTryAgain: () =>
                  _chat.findMessageRelays(unreachable, refresh: true),
            ),
          if (_chat.unannouncedIn(_conversation) case final unannounced
              when unannounced.isNotEmpty)
            UnannouncedBar(
              profiles: widget.profiles,
              pubkeys: unannounced,
              isGroup: isGroup,
            ),
          if (!others.contains(_chat.me) && !_chat.isRequest(_conversation))
            ?widget.nameOffer,
          if (_attachments.isNotEmpty || _coming > 0) _waitingFiles(),
          if (_replyTo case final replyTo?)
            MentionedNames(
              profiles: widget.profiles,
              texts: [_chat.textOf(replyTo)],
              builder: (context, _) => ReplyBar(
                message: replyTo,
                excerpt: excerptOf(l10n, _chat, widget.profiles, replyTo),
                mine: replyTo.sender == _chat.me,
                profiles: widget.profiles,
                onCancel: () => _replyingTo(null),
              ),
            ),
          if (_recorder case final recorder?)
            RecordingBar(
              key: ObjectKey(recorder),
              onDiscard: _discardRecording,
              onSend: _stopRecording,
              onFull: () => _stopRecording(send: false),
            )
          else
            _composer(),
        ],
      ],
    );
  }

  /// Takes the files dropped on [child], where one can point and drag.
  Widget _withDrops(Widget child) {
    final theme = Theme.of(context);
    return DropTarget(
      enable: kIsWeb || !_hasGallery,
      onDragEntered: (_) {
        if (_takesDrops) setState(() => _isDropping = true);
      },
      onDragExited: (_) => setState(() => _isDropping = false),
      onDragDone: _drop,
      child: Stack(
        children: [
          Positioned.fill(child: child),
          if (_isDropping && _canAttach)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  margin: const EdgeInsets.all(8),
                  padding: const EdgeInsets.all(24),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHigh.withValues(
                      alpha: 0.9,
                    ),
                    border: Border.all(
                      color: theme.colorScheme.primary,
                      width: 2,
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    context.l10n.dropFiles,
                    style: theme.textTheme.titleMedium,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Two of them, and enough of the third to tell that there are more.
  Widget _waitingFiles() => ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: 168),
    child: SingleChildScrollView(
      child: Column(
        children: [
          for (final (at, attachment) in _attachments.indexed)
            AttachmentBar(
              key: ObjectKey(attachment),
              attachment: attachment,
              transfer: at == 0 ? _transfer : null,
              onRemove: () => setState(() => _letGo(attachment)),
            ),
          if (_coming > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: LinearProgressIndicator(
                semanticsLabel: context.l10n.loading,
              ),
            ),
        ],
      ),
    ),
  );

  Widget _pendingFiles(List<PendingFile> files) => ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: 200),
    child: SingleChildScrollView(
      child: Column(
        children: [
          for (final file in files)
            PendingFileBar(
              key: ValueKey(file.id),
              file: file,
              onTryAgain: () => _chat.retryFile(file),
              onRemove: () => _chat.cancelFile(file),
            ),
        ],
      ),
    ),
  );

  String _hint(AppLocalizations l10n) {
    if (!_chat.canWrite) return l10n.readOnlyNotice;
    if (!_chat.canReach(_conversation)) return l10n.draftHint;
    final timer = _chat.disappearAfter(_conversation.id);
    return timer > 0
        ? l10n.messageHintDisappearing(formatTimer(l10n, timer))
        : l10n.messageHint;
  }

  /// A phone keeps its photos apart from its files.
  static bool get _hasGallery =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  Widget _attachButton(AppLocalizations l10n) {
    if (!_hasGallery) {
      return IconButton(
        tooltip: l10n.attachFile,
        icon: const Icon(Icons.attach_file),
        onPressed: _canAttach ? () => _pick(pickFiles) : null,
      );
    }
    return PopupMenuButton<Future<GivenFiles> Function()>(
      tooltip: l10n.attachFile,
      enabled: _canAttach,
      icon: const Icon(Icons.attach_file),
      onSelected: _pick,
      itemBuilder: (_) => [
        MenuItem(
          value: () => pickFiles(fromGallery: true),
          child: Text(l10n.photosAndVideos),
        ),
        MenuItem(value: takePhoto, child: Text(l10n.takePhoto)),
        MenuItem(value: pickFiles, child: Text(l10n.files)),
      ],
    );
  }

  /// A phone has them on its keyboard.
  static bool get _hasEmojiKeyboard =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;

  Future<void> _addEmoji() async {
    final emoji = await pickEmoji(context);
    if (emoji == null || !mounted) return;
    final value = _input.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final text = value.text.replaceRange(selection.start, selection.end, emoji);
    _input.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(
        offset: selection.start + emoji.length,
      ),
    );
    _chat.setDraft(_conversation.id, text);
    _focus.requestFocus();
  }

  bool get _canSchedule =>
      !_isEmpty && !_isBusy && _chat.canWrite && _chat.canReach(_conversation);

  /// Centers [button] on the last line of the field, which is higher than the
  /// buttons where a mouse points.
  Widget _besideField(Widget button) => SizedBox(
    height: kMinInteractiveDimension,
    child: Center(widthFactor: 1, child: button),
  );

  Widget _composer() => Padding(
    // the send button ends where the bubbles do, and a padded tap target
    // already keeps it 4 from the edge
    padding: EdgeInsets.fromLTRB(
      4,
      8,
      Theme.of(context).materialTapTargetSize == MaterialTapTargetSize.padded
          ? 12
          : 16,
      12,
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        _besideField(_attachButton(context.l10n)),
        if (!_hasEmojiKeyboard)
          _besideField(
            IconButton(
              tooltip: context.l10n.addEmoji,
              icon: const Icon(Icons.emoji_emotions_outlined),
              onPressed: _chat.canWrite ? _addEmoji : null,
            ),
          ),
        const SizedBox(width: 4),
        Expanded(
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.enter): _send,
              if (_replyTo != null)
                const SingleActivator(LogicalKeyboardKey.escape): () =>
                    _replyingTo(null),
            },
            child: PasteAttachments(
              onPaste: _paste,
              child: NamedByHint(
                controller: _input,
                hint: _hint(context.l10n),
                child: ListenableBuilder(
                  listenable: _input,
                  builder: (context, _) => TextField(
                    controller: _input,
                    focusNode: _focus,
                    enabled: _chat.canWrite,
                    minLines: 1,
                    maxLines: 6,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      hintText: _hint(context.l10n),
                      enabledBorder: quietFieldBorder,
                      disabledBorder: quietFieldBorder,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      suffixIcon: _canSchedule
                          ? IconButton(
                              tooltip: context.l10n.sendLater,
                              icon: const Icon(Icons.schedule_send),
                              onPressed: _schedule,
                            )
                          : null,
                    ),
                    onChanged: (text) => _chat.setDraft(_conversation.id, text),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        ListenableBuilder(
          listenable: _input,
          builder: (context, _) {
            final isEmpty = _isEmpty;
            final canSend =
                _chat.canWrite &&
                _chat.canReach(_conversation) &&
                !_isBusy &&
                !_openingMicrophone;
            // the button that accepts a request is the one to see
            final button = isEmpty && _chat.isRequest(_conversation)
                ? IconButton.new
                : IconButton.filled;
            return _besideField(
              button(
                tooltip: isEmpty ? context.l10n.recordVoice : context.l10n.send,
                icon: Icon(isEmpty ? Icons.mic_none : Icons.arrow_upward),
                onPressed: !canSend
                    ? null
                    : isEmpty
                    ? _record
                    : _send,
              ),
            );
          },
        ),
      ],
    ),
  );
}

/// What the relays still give of what was sent before the conversation showed:
/// when it opened, or when the app was back on it.
class _CatchUp {
  /// Where the user had read until then, see [ChatService.readAt].
  int readAt;

  /// See [ChatService.markerOf]. When it is no longer the one this device
  /// wrote, another one moved it.
  int marker;

  /// In milliseconds. What was sent later is new to nobody.
  final int at;

  /// The messages that were missed, the latest first.
  List<String> missed = const [];

  _CatchUp({required this.readAt, required this.marker, required this.at});
}

/// Leads back to the latest message once it is a screen away, or as soon as it
/// is out of sight when the user went to another one. Once the user reached it,
/// [child] follows those that come.
class _WayBack extends StatefulWidget {
  final ScrollController scroll;

  /// Whether messages wait after the one the user went to.
  final bool isAway;

  /// How many came from the others since the user left the latest one.
  final int missed;
  final VoidCallback onBack;
  final VoidCallback onLatestReached;
  final Widget child;

  const _WayBack({
    super.key,
    required this.scroll,
    required this.isAway,
    required this.missed,
    required this.onBack,
    required this.onLatestReached,
    required this.child,
  });

  @override
  State<_WayBack> createState() => _WayBackState();
}

class _WayBackState extends State<_WayBack> {
  bool _isAtEnd = false;
  bool _isFar = false;

  /// Where the end is gets known once the messages are laid out.
  bool _onMoved(ScrollUpdateNotification moved) {
    if (moved.depth > 0) return false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final position = widget.scroll.position;
      final isAtEnd = position.extentBefore < 1;
      final isFar = position.extentBefore > position.viewportDimension;
      if (isAtEnd) widget.onLatestReached();
      if (isAtEnd == _isAtEnd && isFar == _isFar) return;
      setState(() {
        _isAtEnd = isAtEnd;
        _isFar = isFar;
      });
    });
    return false;
  }

  bool _onResized(ScrollMetricsNotification resized) {
    final ScrollMetricsNotification(:depth, :metrics) = resized;
    if (depth == 0 && _isAtEnd && metrics.extentBefore > 0) {
      widget.scroll.jumpTo(metrics.minScrollExtent);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(
        child: NotificationListener<ScrollMetricsNotification>(
          onNotification: _onResized,
          child: NotificationListener<ScrollUpdateNotification>(
            onNotification: _onMoved,
            child: widget.child,
          ),
        ),
      ),
      if (widget.isAway ? !_isAtEnd : _isFar)
        Positioned(
          right: 12,
          bottom: 8,
          child: IconButton.filledTonal(
            tooltip: context.l10n.latestMessages,
            icon: Badge(
              isLabelVisible: widget.missed > 0,
              // the message itself is not laid out where it is far
              label: Semantics(
                liveRegion: true,
                child: Text(
                  '${widget.missed}',
                  semanticsLabel: context.l10n.unreadCount(widget.missed),
                ),
              ),
              backgroundColor: Theme.of(context).colorScheme.primary,
              child: const Icon(Icons.keyboard_double_arrow_down),
            ),
            onPressed: widget.onBack,
          ),
        ),
    ],
  );
}

/// The messages that give the group another name than it had [after] those
/// that came before.
Set<String> _renamesIn(List<ChatMessage> messages, {String? after}) {
  final renames = <String>{};
  var current = after ?? '';
  for (final message in messages) {
    final subject = message.subject;
    if (subject == null || subject == current) continue;
    current = subject;
    renames.add(message.id);
  }
  return renames;
}

/// Between what the user had read when the conversation opened and the rest.
class _UnreadLine extends StatelessWidget {
  const _UnreadLine();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.primary;
    final line = Expanded(child: Divider(color: color));
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 16, 0, 4),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            line,
            Container(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth - 32),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Semantics(
                header: true,
                child: Text(
                  context.l10n.newMessages,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelMedium?.copyWith(color: color),
                ),
              ),
            ),
            line,
          ],
        ),
      ),
    );
  }
}

class _DayLine extends StatelessWidget {
  final int createdAt;

  const _DayLine(this.createdAt);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 4),
      child: Semantics(
        header: true,
        child: Text(
          formatDay(context, createdAt),
          textAlign: TextAlign.center,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// Who gave the group which name, between the messages.
class _Renamed extends StatelessWidget {
  final ChatMessage message;
  final bool mine;
  final bool announce;
  final Profiles profiles;

  const _Renamed({
    required this.message,
    required this.mine,
    required this.announce,
    required this.profiles,
  });

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: profiles.of(message.sender),
    builder: (context, snapshot) {
      final l10n = context.l10n;
      final theme = Theme.of(context);
      final who = profiles.nameOf(message.sender);
      final name = message.subject!;
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 12, 24, 4),
        child: Semantics(
          // once the name is known, or it would be read twice
          liveRegion:
              announce && snapshot.connectionState == ConnectionState.done,
          child: Text(
            name.isEmpty
                ? (mine
                      ? l10n.youRemovedGroupName
                      : l10n.memberRemovedGroupName(who))
                : (mine
                      ? l10n.youNamedGroup(name)
                      : l10n.memberNamedGroup(who, name)),
            textAlign: TextAlign.center,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    },
  );
}

/// What tells a stranger from someone whose name and picture they took. Their
/// NIP-05 domain is not asked: it would learn who reads the request.
class _NpubUnderName extends StatelessWidget {
  final Profiles profiles;
  final String pubkey;

  const _NpubUnderName({required this.profiles, required this.pubkey});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: profiles,
    builder: (context, _) {
      // without a name, the title is the npub already
      if (profiles.known(pubkey)?.name == null) return const SizedBox.shrink();
      final theme = Theme.of(context);
      return Text(
        shortNpub(pubkey),
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    },
  );
}

class _CallButton extends StatelessWidget {
  final Calls calls;
  final bool enabled;
  final void Function(bool isVideo) onCall;

  const _CallButton({
    required this.calls,
    required this.enabled,
    required this.onCall,
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: calls,
    builder: (context, _) => PopupMenuButton<bool>(
      tooltip: context.l10n.call,
      enabled: enabled && !calls.isBusy,
      icon: const Icon(Icons.call_outlined),
      onSelected: onCall,
      itemBuilder: (context) => [
        MenuItem(value: false, child: Text(context.l10n.voiceCall)),
        MenuItem(value: true, child: Text(context.l10n.videoCall)),
      ],
    ),
  );
}
