import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart' show IterableExtension;
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';

import '../calls/calls.dart';
import '../cashu_tokens.dart';
import '../chat/chat_service.dart';
import '../chat/deliveries.dart';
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
import 'cashu_card.dart';
import 'custom_emoji.dart';
import 'emoji_choice.dart';
import 'file_widgets.dart';
import 'form_widgets.dart';
import 'forward_dialog.dart';
import 'given_file.dart';
import 'l10n.dart';
import 'lightning_card.dart';
import 'link_preview_card.dart';
import 'link_text.dart';
import 'lost_files.dart';
import 'markdown.dart';
import 'media_types.dart';
import 'menu_item.dart';
import 'moderation.dart';
import 'pasted_files.dart';
import 'payments.dart';
import 'profile_widgets.dart';
import 'removal.dart';
import 'scheduled_messages.dart';
import 'scheduler_dialog.dart';
import 'theme.dart';
import 'voice_recorder.dart';

DateTime _dateOf(int createdAt) =>
    DateTime.fromMillisecondsSinceEpoch(createdAt * 1000);

String _hourOf(BuildContext context, int createdAt) =>
    TimeOfDay.fromDateTime(_dateOf(createdAt)).format(context);

/// In UTC, or a change of hour would make a day 23 hours long.
int _daysAgo(DateTime time) {
  final now = DateTime.now();
  return DateTime.utc(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime.utc(time.year, time.month, time.day)).inDays;
}

// French writes "samedi" in lowercase, even at the start of a line
String _capitalized(String date) => date[0].toUpperCase() + date.substring(1);

String formatTime(BuildContext context, int createdAt) {
  final time = _dateOf(createdAt);
  return switch (_daysAgo(time)) {
    0 => _hourOf(context, createdAt),
    1 => context.l10n.yesterday,
    >= 2 && < 7 => _capitalized(
      DateFormat.EEEE(Localizations.localeOf(context).toString()).format(time),
    ),
    _ => MaterialLocalizations.of(context).formatShortMonthDay(time),
  };
}

/// The day of [createdAt], above the messages of that day.
String formatDay(BuildContext context, int createdAt) {
  final day = _dateOf(createdAt);
  final now = DateTime.now();
  if (DateUtils.isSameDay(day, now)) return context.l10n.today;
  if (DateUtils.isSameDay(day, DateTime(now.year, now.month, now.day - 1))) {
    return context.l10n.yesterday;
  }
  final locale = Localizations.localeOf(context).toString();
  return _capitalized(
    day.year == now.year
        ? DateFormat.MMMMEEEEd(locale).format(day)
        : DateFormat.yMMMMEEEEd(locale).format(day),
  );
}

/// [seconds] in the largest unit that counts them whole.
String formatTimer(AppLocalizations l10n, int seconds) {
  if (seconds % 604800 == 0) return l10n.weeks(seconds ~/ 604800);
  if (seconds % 86400 == 0) return l10n.days(seconds ~/ 86400);
  if (seconds % 3600 == 0) return l10n.hours(seconds ~/ 3600);
  return l10n.minutes((seconds / 60).ceil());
}

/// What stands for [message] where it is quoted, on one line.
String _excerptOf(
  AppLocalizations l10n,
  ChatService chat,
  ChatMessage message,
) => switch (message.file) {
  final file? => fileLabel(l10n, file),
  null => plainTextOf(
    namePayments(l10n, chat.textOf(message)),
  ).replaceAll(RegExp(r'\s+'), ' ').trim(),
};

const _timers = [300, 3600, 86400, 604800, 2419200];

/// Between the messages and the sides, inside the band of a message.
const _margin = EdgeInsets.symmetric(horizontal: 16);

/// Whether a finger is what points, on a phone or a tablet: a long press and
/// a swipe act on a message, whose text is then selected from its menu.
bool get _fingerFirst =>
    defaultTargetPlatform == TargetPlatform.iOS ||
    defaultTargetPlatform == TargetPlatform.android;

/// Sets after how long what the user sends to a conversation disappears.
Future<void> _pickDisappearAfter(
  BuildContext context,
  ChatService chat,
  String conversationId,
) async {
  final l10n = context.l10n;
  final current = chat.disappearAfter(conversationId);
  final picked = await showDialog<int>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(l10n.disappearingMessages),
      children: [
        for (final seconds in [0, ..._timers])
          ListTile(
            selected: seconds == current,
            selectedTileColor: Colors.transparent,
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(
              seconds == 0 ? l10n.disappearOff : formatTimer(l10n, seconds),
            ),
            trailing: seconds == current ? const Icon(Icons.check) : null,
            onTap: () => Navigator.of(context).pop(seconds),
          ),
      ],
    ),
  );
  if (picked != null) chat.setDisappearAfter(conversationId, picked);
}

const _muteFor = [
  Duration(hours: 1),
  Duration(hours: 8),
  Duration(days: 1),
  Duration(days: 7),
];

/// The entry of a menu that silences the notifications of [conversationId],
/// for as long as the user picks, or that lets them ring again.
MenuItem<VoidCallback> muteAction(
  BuildContext context, {
  required ChatService chat,
  required String conversationId,
}) {
  final l10n = context.l10n;
  if (chat.isMuted(conversationId)) {
    return MenuItem(
      enabled: chat.canWrite,
      value: () => chat.unmute(conversationId),
      child: Text(l10n.unmute),
    );
  }
  Future<void> pick() async {
    final picked = await showDialog<({Duration? duration})>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(l10n.mute),
        children: [
          for (final duration in [..._muteFor, null])
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(
                duration == null
                    ? l10n.muteForGood
                    : formatTimer(l10n, duration.inSeconds),
              ),
              onTap: () => Navigator.of(context).pop((duration: duration)),
            ),
        ],
      ),
    );
    if (picked != null) chat.mute(conversationId, duration: picked.duration);
  }

  return MenuItem(enabled: chat.canWrite, value: pick, child: Text(l10n.mute));
}

/// A crossed bell, which says until when the notifications of a
/// conversation are silent.
class MutedMark extends StatelessWidget {
  final ChatService chat;
  final String conversationId;
  final double size;

  const MutedMark({
    super.key,
    required this.chat,
    required this.conversationId,
    this.size = 16,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final label = switch (chat.mutedUntil(conversationId)) {
      null => l10n.muted,
      final until => l10n.mutedUntil(_untilText(context, until)),
    };
    return Tooltip(
      message: label,
      child: Icon(
        Icons.notifications_off_outlined,
        size: size,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }

  static String _untilText(BuildContext context, int seconds) {
    final hour = _hourOf(context, seconds);
    final at = _dateOf(seconds);
    if (DateUtils.isSameDay(at, DateTime.now())) return hour;
    final locale = Localizations.localeOf(context).toString();
    return '${DateFormat.MMMEd(locale).format(at)} $hour';
  }
}

/// Name and members of the group [conversation], as the entries of a menu
/// whose value is called once picked.
List<PopupMenuEntry<VoidCallback>> groupActions(
  BuildContext context, {
  required ChatService chat,
  required Profiles profiles,
  required Conversation conversation,
}) => [
  MenuItem(
    enabled: chat.canWrite,
    value: () => showDialog<void>(
      context: context,
      builder: (_) => GroupNameDialog(chat: chat, conversation: conversation),
    ),
    child: Text(context.l10n.nameGroup),
  ),
  MenuItem(
    value: () => showDialog<void>(
      context: context,
      builder: (_) => MembersDialog(
        chat: chat,
        profiles: profiles,
        conversation: conversation,
      ),
    ),
    child: Text(context.l10n.members),
  ),
];

/// Names a group for every member.
class GroupNameDialog extends StatefulWidget {
  final ChatService chat;
  final Conversation conversation;

  const GroupNameDialog({
    super.key,
    required this.chat,
    required this.conversation,
  });

  @override
  State<GroupNameDialog> createState() => _GroupNameDialogState();
}

class _GroupNameDialogState extends State<GroupNameDialog> {
  late final _name = TextEditingController(
    text: widget.chat.subjectOf(widget.conversation),
  );
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_sending) return;
    final l10n = context.l10n;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.chat.setSubject(widget.conversation, _name.text);
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = l10n.notSent('$e');
      });
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.nameGroup),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              inputFormatters: [LengthLimitingTextInputFormatter(80)],
              decoration: InputDecoration(
                labelText: l10n.groupName,
                helperText: l10n.groupNameHelper,
                helperMaxLines: 3,
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              ErrorText(_error!),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _sending ? null : _submit,
          child: Text(l10n.save),
        ),
      ],
    );
  }
}

/// Gives a message the user sent another text.
class _EditMessageDialog extends StatefulWidget {
  final ChatService chat;
  final ChatMessage message;

  const _EditMessageDialog({required this.chat, required this.message});

  @override
  State<_EditMessageDialog> createState() => _EditMessageDialogState();
}

class _EditMessageDialogState extends State<_EditMessageDialog> {
  late final _text = TextEditingController(
    text: widget.chat.textOf(widget.message),
  );
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final text = _text.text.trim();
    if (_sending || text.isEmpty) return;
    final l10n = context.l10n;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.chat.editMessage(widget.message, text);
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = l10n.notSent('$e');
      });
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.editMessage),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.enter): _submit,
              },
              child: TextField(
                controller: _text,
                autofocus: true,
                minLines: 1,
                maxLines: 6,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  labelText: l10n.messageHint,
                  helperText: l10n.editMessageHelper,
                  helperMaxLines: 3,
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              ErrorText(_error!),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _sending ? null : _submit,
          child: Text(l10n.save),
        ),
      ],
    );
  }
}

/// A message a conversation opens at. Each tap on a search result makes
/// one, so the same message can be shown again.
class MessageTarget {
  final String id;

  MessageTarget(this.id);
}

class ChatView extends StatefulWidget {
  final ChatService chat;
  final Profiles profiles;
  final Conversation conversation;

  /// Whether it is a request from someone on the allowlist.
  final bool isListed;
  final bool showBack;

  /// Null to open at the latest message.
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
  final _fromTarget = GlobalKey();
  MessageTarget? _target;

  /// The one the conversation goes to once it is read back that far.
  MessageTarget? _sought;
  String? _newestAtOpen;
  String? _lastSentAtOpen;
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
    _isRequest = _chat.isRequest(_conversation);
    _chat.addListener(_onChat);
    _markRead();
    _lifecycle = AppLifecycleListener(
      onShow: _markRead,
      onResume: () async => _attach(await _request.lost()),
    );
    _findMessageRelays();
    _stopPastedFiles = listenForPastedFiles(
      accepts: () => _focus.hasFocus && _canAttach,
      onFiles: _attach,
    );
    if (widget.given case final given?) _attachLater(given);
    _goToTarget(widget.target);
    if (_conversation.messages.length < _screenful) {
      unawaited(_chat.readOlder(_conversation));
    }
  }

  static const _screenful = 20;

  /// What comes while the app is out of sight stays unread.
  void _markRead() {
    switch (WidgetsBinding.instance.lifecycleState) {
      case AppLifecycleState.hidden ||
          AppLifecycleState.paused ||
          AppLifecycleState.detached:
        return;
      case AppLifecycleState.resumed || AppLifecycleState.inactive || null:
        _chat.markRead(_conversation);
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
    _target = target;
    if (target != null) _fillAboveTarget();
  }

  Future<void> _seek(MessageTarget target) async {
    await _chat.readBackTo(_conversation, target.id);
    if (!mounted || !identical(_sought, target)) return;
    setState(() {
      _sought = null;
      _target = target;
    });
    _fillAboveTarget();
  }

  @override
  void dispose() {
    _chat.removeListener(_onChat);
    _lifecycle.dispose();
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

  void _goTo(ChatMessage message) =>
      setState(() => _goToTarget(MessageTarget(message.id)));

  /// Back to the latest message, where what the user sends shows.
  void _showLatest() {
    if ((_target ?? _sought) != null) setState(() => _goToTarget(null));
  }

  void _onChat() {
    if (!mounted) return;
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

  Future<void> _sendAgain(ChatMessage message) async {
    final l10n = context.l10n;
    setState(() => _error = null);
    try {
      await _chat.sendAgain(message);
    } on Exception catch (e) {
      if (mounted) setState(() => _error = l10n.notSent('$e'));
    }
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
    if ((inviterIn(uri), widget.onOpen) case (final pubkey?, final onOpen?)) {
      return onOpen(_chat.conversationWith({pubkey}));
    }
    final l10n = context.l10n;
    final opened = await openLink(uri);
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
      final its = DateUtils.dateOnly(_dateOf(message.createdAt));
      if (day != null && !its.isAfter(day)) continue;
      startsDay.add(at);
      day = its;
    }
    final blocked = _chat.everyoneBlocked(_conversation);
    final canSend = _chat.canWrite && _chat.canReach(_conversation);
    final timer = _chat.disappearAfter(_conversation.id);
    void pickTimer() => _pickDisappearAfter(context, _chat, _conversation.id);
    int indexOfKey(Key key) {
      final id = (key as ValueKey<String>).value;
      return messages.indexWhere((message) => message.id == id);
    }

    // the messages up to the target, and those after it, which wait under
    // the screen
    final target = _target == null
        ? -1
        : messages.indexWhere((message) => message.id == _target!.id);
    final upTo = target < 0 ? messages.length : target + 1;
    final after = messages.length - upTo;
    Widget item(int at) {
      if (at < _screenful) unawaited(_chat.readOlder(_conversation));
      final message = messages[at];
      final isDayStart = startsDay.contains(at);
      // a bubble under the line of a new day or of a new name starts over
      final previous = !isDayStart && hasBubble(messages[at - 1])
          ? messages[at - 1]
          : null;
      final mine = message.sender == _chat.me;
      // one that came in while the conversation is open
      final announce =
          at == messages.length - 1 && !mine && message.id != _newestAtOpen;
      return Column(
        key: ValueKey(message.id),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isDayStart)
            Padding(padding: _margin, child: _DayLine(message.createdAt)),
          if (renames.contains(message.id))
            Padding(
              padding: _margin,
              child: _Renamed(
                message: message,
                mine: mine,
                announce: announce,
                profiles: widget.profiles,
              ),
            ),
          if (hasBubble(message))
            _Bubble(
              message: message,
              mine: mine,
              showSender:
                  isGroup && !mine && previous?.sender != message.sender,
              startsGroup: previous?.sender != message.sender,
              announce: announce,
              found: at == target,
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
                          _EditMessageDialog(chat: _chat, message: message),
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
              padding: _margin,
              child: _DeliveryNote(
                message: message,
                isLast: message.id == lastSent,
                announce: message.id != _lastSentAtOpen,
                chat: _chat,
                profiles: widget.profiles,
                onTryAgain: () => _sendAgain(message),
              ),
            ),
        ],
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 16, 8),
          child: Row(
            children: [
              if (widget.showBack)
                const BackButton()
              else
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
              : _withWayBack(
                  isAway: after > 0,
                  child: CustomScrollView(
                    // a new position, at the target or at the latest message
                    key: ObjectKey(_target),
                    controller: _scroll,
                    reverse: true,
                    center: _fromTarget,
                    slivers: [
                      SliverPadding(
                        padding: EdgeInsets.only(bottom: after > 0 ? 12 : 0),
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
                          top: 12,
                          bottom: after > 0 ? 0 : 12,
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
            entries: scheduled,
            onTap: () => showDialog<void>(
              context: context,
              builder: (_) => ScheduledDialog(
                chat: _chat,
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
          _RequestBar(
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
            ComposerBar(
              text: Semantics(
                liveRegion: true,
                child: !isGroup
                    ? Text(l10n.personUnreachable)
                    : unreachable.length == others.length
                    ? Text(l10n.groupUnreachable)
                    : _Names(
                        profiles: widget.profiles,
                        pubkeys: unreachable,
                        builder: (names) =>
                            Text(l10n.membersUnreachable(names)),
                      ),
              ),
              action: _TryAgainButton(
                onPressed: () =>
                    _chat.findMessageRelays(unreachable, refresh: true),
              ),
            ),
          if (_chat.unannouncedIn(_conversation) case final unannounced
              when unannounced.isNotEmpty)
            _UnannouncedBar(
              profiles: widget.profiles,
              pubkeys: unannounced,
              isGroup: isGroup,
            ),
          if (!others.contains(_chat.me) && !_chat.isRequest(_conversation))
            ?widget.nameOffer,
          if (_attachments.isNotEmpty || _coming > 0) _waitingFiles(),
          if (_replyTo case final replyTo?)
            _ReplyBar(
              message: replyTo,
              excerpt: _excerptOf(l10n, _chat, replyTo),
              mine: replyTo.sender == _chat.me,
              profiles: widget.profiles,
              onCancel: () => _replyingTo(null),
            ),
          if (_recorder case final recorder?)
            _RecordingBar(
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

  /// The messages after the one the user went to wait under the screen.
  Widget _withWayBack({required bool isAway, required Widget child}) => Stack(
    children: [
      Positioned.fill(child: child),
      if (isAway)
        Positioned(
          right: 12,
          bottom: 8,
          child: IconButton.filledTonal(
            tooltip: context.l10n.latestMessages,
            icon: const Icon(Icons.keyboard_double_arrow_down),
            onPressed: _showLatest,
          ),
        ),
    ],
  );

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

/// Who gave the group which name, between the messages.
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

/// What the user should know before they write, where they would.
class ComposerBar extends StatelessWidget {
  final Widget text;
  final Widget? action;

  const ComposerBar({super.key, required this.text, required this.action});

  @override
  Widget build(BuildContext context) => Container(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    padding: const EdgeInsets.fromLTRB(18, 12, 8, 12),
    child: Row(
      children: [
        Expanded(child: text),
        ?action,
      ],
    ),
  );
}

/// Says that [pubkeys] may miss the messages, and why once asked.
class _UnannouncedBar extends StatefulWidget {
  final Profiles profiles;
  final Set<String> pubkeys;
  final bool isGroup;

  const _UnannouncedBar({
    required this.profiles,
    required this.pubkeys,
    required this.isGroup,
  });

  @override
  State<_UnannouncedBar> createState() => _UnannouncedBarState();
}

class _UnannouncedBarState extends State<_UnannouncedBar> {
  var _isDetailed = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ComposerBar(
      text: Semantics(
        liveRegion: true,
        child: !widget.isGroup
            ? Text(
                _isDetailed
                    ? l10n.personUnannounced
                    : l10n.personMayMissMessages,
              )
            : _Names(
                profiles: widget.profiles,
                pubkeys: widget.pubkeys,
                builder: (names) => Text(
                  _isDetailed
                      ? l10n.membersUnannounced(names)
                      : l10n.membersMayMissMessages(names),
                ),
              ),
      ),
      action: _isDetailed
          ? null
          : TextButton(
              onPressed: () => setState(() => _isDetailed = true),
              child: Text(l10n.details),
            ),
    );
  }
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

/// What to do of a conversation strangers started.
class _RequestBar extends StatelessWidget {
  final String text;

  /// Null when none of them is on the allowlist.
  final String? reputation;

  /// Null where the user cannot, or where there is not one account to block.
  final VoidCallback? onDelete, onBlock, onAccept;

  const _RequestBar({
    required this.text,
    required this.reputation,
    required this.onDelete,
    required this.onBlock,
    required this.onAccept,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: scheme.surfaceContainerLow,
      padding: const EdgeInsets.fromLTRB(18, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text),
          if (reputation case final reputation?) ...[
            const SizedBox(height: 8),
            Text(reputation),
            Details(l10n.allowlistDetails),
          ],
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              spacing: 4,
              children: [
                TextButton(
                  style: TextButton.styleFrom(foregroundColor: scheme.error),
                  onPressed: onDelete,
                  child: Text(l10n.delete),
                ),
                if (onBlock != null)
                  TextButton(onPressed: onBlock, child: Text(l10n.block)),
                FilledButton(onPressed: onAccept, child: Text(l10n.accept)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// In the place of the field while the microphone is open.
class _RecordingBar extends StatefulWidget {
  final VoidCallback onDiscard;
  final VoidCallback onSend;

  /// It lasts as long as it may.
  final VoidCallback onFull;

  const _RecordingBar({
    super.key,
    required this.onDiscard,
    required this.onSend,
    required this.onFull,
  });

  static const _longest = Duration(minutes: 10);

  @override
  State<_RecordingBar> createState() => _RecordingBarState();
}

class _RecordingBarState extends State<_RecordingBar> {
  final _elapsed = Stopwatch()..start();
  late final Timer _ticks;

  @override
  void initState() {
    super.initState();
    _ticks = Timer.periodic(const Duration(seconds: 1), (ticks) {
      setState(() {});
      if (_elapsed.elapsed < _RecordingBar._longest) return;
      ticks.cancel();
      widget.onFull();
    });
  }

  @override
  void dispose() {
    _ticks.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): widget.onDiscard,
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 12, 12),
        child: Row(
          children: [
            IconButton(
              tooltip: l10n.discardRecording,
              icon: const Icon(Icons.delete_outline),
              onPressed: widget.onDiscard,
            ),
            const SizedBox(width: 8),
            Icon(Icons.mic, color: scheme.error, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Semantics(liveRegion: true, child: Text(l10n.recording)),
            ),
            ExcludeSemantics(
              child: Text(
                formatDuration(_elapsed.elapsed),
                style: const TextStyle(
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(width: 12),
            IconButton.filled(
              autofocus: true,
              tooltip: l10n.send,
              icon: const Icon(Icons.arrow_upward),
              onPressed: widget.onSend,
            ),
          ],
        ),
      ),
    );
  }
}

/// Disabled until what it started ends.
class _TryAgainButton extends StatefulWidget {
  final Future<void> Function() onPressed;

  const _TryAgainButton({required this.onPressed});

  @override
  State<_TryAgainButton> createState() => _TryAgainButtonState();
}

class _TryAgainButtonState extends State<_TryAgainButton> {
  bool _busy = false;

  Future<void> _press() async {
    setState(() => _busy = true);
    try {
      await widget.onPressed();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: _busy ? null : _press,
    child: Text(context.l10n.tryAgain),
  );
}

/// The names of [pubkeys] in a sentence, once they are read.
class _Names extends StatelessWidget {
  final Profiles profiles;
  final Iterable<String> pubkeys;
  final Widget Function(String names) builder;

  const _Names({
    required this.profiles,
    required this.pubkeys,
    required this.builder,
  });

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: Future.wait(pubkeys.map(profiles.of)),
    builder: (context, _) => builder(
      [for (final pubkey in pubkeys) profiles.nameOf(pubkey)].join(', '),
    ),
  );
}

/// Under a message the user sent, who it did not reach. The last one also says
/// that it is on its way, then that it was sent. The last note says whether it
/// is kept elsewhere than on this device.
class _DeliveryNote extends StatelessWidget {
  final ChatMessage message;
  final bool isLast;

  /// Whether a screen reader says by itself what became of the last one.
  final bool announce;
  final ChatService chat;
  final Profiles profiles;
  final Future<void> Function() onTryAgain;

  const _DeliveryNote({
    required this.message,
    required this.isLast,
    required this.announce,
    required this.chat,
    required this.profiles,
    required this.onTryAgain,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final isNote = message.isNote;
    final states = chat.deliveriesOf(message.id);
    final recipients = message.participants.length - 1;
    final isOnlyHere =
        isNote &&
        isLast &&
        states.isNotEmpty &&
        !states.containsValue(DeliveryState.sending);

    Widget line(String text, Color color) => Text(
      text,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
    );

    Widget row(
      IconData icon,
      Color color,
      Widget text, {
      String? iconLabel,
      bool announce = true,
    }) => Semantics(
      liveRegion: announce,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color, semanticLabel: iconLabel),
          const SizedBox(width: 4),
          Flexible(child: text),
        ],
      ),
    );

    Widget? problem(
      DeliveryState state, {
      required String toAll,
      required String Function(String names) toSome,
      required IconData icon,
      required Color color,
    }) {
      final missed = [
        for (final MapEntry(key: recipient, :value) in states.entries)
          if (value == state) recipient,
      ];
      if (missed.isEmpty) return null;
      return row(
        icon,
        color,
        missed.length == recipients
            ? line(toAll, color)
            : _Names(
                profiles: profiles,
                pubkeys: missed,
                builder: (names) => line(toSome(names), color),
              ),
      );
    }

    Widget? progress() {
      final color = scheme.onSurfaceVariant;
      if (chat.hasArrived(message)) {
        return row(
          Icons.check,
          color,
          line(isNote ? l10n.noteSaved : l10n.messageSent, color),
          announce: announce,
        );
      }
      if (states.isEmpty) return null;
      if (isOnlyHere) {
        return row(
          Icons.cloud_off_outlined,
          color,
          line(l10n.noteOnlyHere, color),
          announce: announce,
        );
      }
      return row(
        Icons.schedule,
        color,
        // as high as the text that takes its place
        line('', color),
        iconLabel: isNote ? l10n.noteSaving : l10n.messageSending,
        announce: false,
      );
    }

    final problems = [
      if (!isNote) ...[
        ?problem(
          DeliveryState.failed,
          toAll: l10n.messageNotSent,
          toSome: l10n.messageNotSentTo,
          icon: Icons.error_outline,
          color: scheme.error,
        ),
        ?problem(
          DeliveryState.waiting,
          toAll: l10n.messageWaiting,
          toSome: l10n.messageWaitingFor,
          icon: Icons.schedule,
          color: scheme.onSurfaceVariant,
        ),
      ],
    ];
    final notes = [
      ...problems,
      if (problems.isEmpty && isLast) ?progress(),
      if (problems.isNotEmpty || (isOnlyHere && chat.dataRelays.isNotEmpty))
        _TryAgainButton(onPressed: onTryAgain),
    ];
    if (notes.isEmpty) return const SizedBox();
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      children: notes,
    );
  }
}

/// The message the next one answers, above the field where it is typed.
class _ReplyBar extends StatelessWidget {
  final ChatMessage message;
  final String excerpt;
  final bool mine;
  final Profiles profiles;
  final VoidCallback onCancel;

  const _ReplyBar({
    required this.message,
    required this.excerpt,
    required this.mine,
    required this.profiles,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.fromLTRB(12, 4, 0, 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            Icons.reply,
            size: 18,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FutureBuilder(
                  future: profiles.of(message.sender),
                  builder: (context, _) => Text(
                    mine
                        ? l10n.replyingToYourself
                        : l10n.replyingTo(profiles.nameOf(message.sender)),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Text(excerpt, maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          IconButton(
            tooltip: l10n.cancelReply,
            icon: const Icon(Icons.close),
            onPressed: onCancel,
          ),
        ],
      ),
    );
  }
}

/// The message a bubble answers, at its top.
class _Quote extends StatelessWidget {
  /// What it says on one line, null when this device does not hold it.
  final String? excerpt;

  /// Who wrote it, as the user reads it.
  final String who;
  final Color foreground;

  /// Goes to it.
  final VoidCallback? onTap;

  const _Quote({
    required this.excerpt,
    required this.who,
    required this.foreground,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final faded = foreground.withValues(alpha: 0.8);
    final excerpt = this.excerpt;
    final quote = Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.only(left: 8),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: faded, width: 3)),
      ),
      child: excerpt == null
          ? Text(
              l10n.answeredMessageUnavailable,
              style: TextStyle(
                color: faded,
                fontSize: 13,
                fontStyle: FontStyle.italic,
              ),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  who,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: foreground,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  excerpt,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: faded, fontSize: 13, height: 1.3),
                ),
              ],
            ),
    );
    if (onTap == null) return quote;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: quote,
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  final ChatMessage message;
  final bool mine;
  final bool showSender;
  final bool startsGroup;
  final bool announce;

  /// Whether a search opened the conversation at this message.
  final bool found;
  final bool loadsImage;

  /// Where the page the text names is described from, null to show no
  /// preview: its site learns who reads it, as the server of an image does.
  final LinkPreviews? previews;

  /// Who reacted, by emoji.
  final Map<String, Set<String>> reactions;

  /// The message this one answers, null when it answers none or this device
  /// does not hold it.
  final ChatMessage? answered;

  /// Whether its sender changed its text.
  final bool edited;

  /// Gives a reaction or takes it back. Null where the user cannot send one.
  final void Function(String emoji)? onReact;

  /// Goes to the message this one answers.
  final void Function(ChatMessage answered) onShowAnswered;
  final void Function(Uri uri) onOpenLink;

  /// Opens a wallet. Null for what the user sent: others pay it.
  final void Function(LightningInvoice invoice)? onPay;

  /// Makes this message the one the next answers, sends it to another
  /// conversation, gives it another text, or deletes it. Null where the user
  /// cannot.
  final VoidCallback? onReply, onForward, onEdit, onDelete;

  /// Whether one may ask who reacted.
  final bool isGroup;
  final ChatService chat;
  final Profiles profiles;

  const _Bubble({
    required this.message,
    required this.mine,
    required this.showSender,
    required this.startsGroup,
    required this.announce,
    required this.found,
    required this.loadsImage,
    required this.previews,
    required this.reactions,
    required this.answered,
    required this.edited,
    required this.onReact,
    required this.onShowAnswered,
    required this.onOpenLink,
    required this.onPay,
    required this.onReply,
    required this.onForward,
    required this.onEdit,
    required this.onDelete,
    required this.isGroup,
    required this.chat,
    required this.profiles,
  });

  Future<void> _showReactions(BuildContext context) => showDialog<void>(
    context: context,
    builder: (_) => _ReactionsDialog(
      chat: chat,
      profiles: profiles,
      message: message,
      loadsImage: loadsImage,
    ),
  );

  /// Shows the text where a long press and a drag select it.
  Future<void> _selectText(BuildContext context) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.selectText),
      scrollable: true,
      content: SelectableText(chat.textOf(message)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.close),
        ),
      ],
    ),
  );

  /// The pages the text names, once each.
  Set<Uri> get _pages => message.file == null
      ? {for (final piece in markdownOf(chat.textOf(message))) ?piece.link}
      : const {};

  bool get _hasActions =>
      message.file == null ||
      onReply != null ||
      answered != null ||
      (isGroup && reactions.isNotEmpty);

  List<PopupMenuEntry<VoidCallback>> _actions(BuildContext context) => [
    if (onReact case final onReact?)
      _QuickReactions(
        given: {
          for (final MapEntry(key: emoji, value: senders) in reactions.entries)
            if (senders.contains(chat.me)) emoji,
        },
        onReact: onReact,
        onPickOther: () async {
          final emoji = await pickEmoji(context);
          if (emoji != null) onReact(emoji);
        },
      ),
    if (onReply != null)
      MenuItem(value: onReply, child: Text(context.l10n.reply)),
    if (onForward != null)
      MenuItem(value: onForward, child: Text(context.l10n.forward)),
    if (answered case final answered?)
      MenuItem(
        value: () => onShowAnswered(answered),
        child: Text(context.l10n.goToAnswered),
      ),
    if (isGroup && reactions.isNotEmpty)
      MenuItem(
        value: () => _showReactions(context),
        child: Text(context.l10n.seeReactions),
      ),
    // a right click takes the place of the menu of the text
    if (message.file == null)
      MenuItem(
        value: () =>
            Clipboard.setData(ClipboardData(text: chat.textOf(message))),
        child: Text(context.l10n.copyText),
      ),
    if (message.file == null && _fingerFirst)
      MenuItem(
        value: () => _selectText(context),
        child: Text(context.l10n.selectText),
      ),
    // a keyboard and a screen reader do not reach those in the text
    if (message.file == null) ...[
      for (final (:token, start: _, end: _) in cashuTokensIn(
        chat.textOf(message),
      ).take(3))
        MenuItem(
          value: () => Clipboard.setData(ClipboardData(text: token.encoded)),
          child: Text(
            context.l10n.copyCashuTokenOf(cashuAmount(context.l10n, token)),
          ),
        ),
      for (final (:invoice, start: _, end: _) in lightningInvoicesIn(
        chat.textOf(message),
      ).take(3))
        ..._invoiceActions(context.l10n, invoice),
    ],
    for (final page in _pages.take(3))
      MenuItem(
        value: () => onOpenLink(page),
        child: Text(context.l10n.openLink(page.host)),
      ),
    if (onEdit != null) MenuItem(value: onEdit, child: Text(context.l10n.edit)),
    if (onDelete != null)
      MenuItem(
        value: onDelete,
        destroys: true,
        child: Text(context.l10n.delete),
      ),
  ];

  List<MenuItem<VoidCallback>> _invoiceActions(
    AppLocalizations l10n,
    LightningInvoice invoice,
  ) {
    final amount = invoiceAmount(l10n, invoice);
    return [
      if (onPay case final onPay? when !invoice.isExpired)
        MenuItem(
          value: () => onPay(invoice),
          child: Text(
            amount == null
                ? l10n.payInvoiceOfAnyAmount
                : l10n.payInvoiceOf(amount),
          ),
        ),
      MenuItem(
        value: () => Clipboard.setData(ClipboardData(text: invoice.encoded)),
        child: Text(
          amount == null ? l10n.copyInvoice : l10n.copyInvoiceOf(amount),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasActions) return _row(context, null);
    return _MenuOnHover(items: _actions, opensOnLeft: mine, builder: _row);
  }

  /// Opens the menu at the height where it is right-clicked.
  Widget _withMenu(BuildContext context, _Menu menu) => RawGestureDetector(
    gestures: {
      _RightClick: GestureRecognizerFactoryWithHandlers<_RightClick>(
        _RightClick.new,
        (click) => click
          ..overText = message.file == null
          ..onSecondaryTapUp = (details) =>
              menu.openAt(details.globalPosition.dy),
      ),
    },
    child: _described(context),
  );

  Widget _row(BuildContext context, _Menu? menu) {
    final theme = Theme.of(context);
    // the band of an open menu leaves the bubbles as far apart as before
    return Padding(
      padding: EdgeInsets.only(top: startsGroup ? 8 : 0),
      child: _ByFinger(
        onLongPress: menu == null ? null : (at) => menu.openAt(at.dy),
        onSwipe: onReply,
        child: ColoredBox(
          color: menu?.isOpen ?? false
              ? theme.colorScheme.primary.withValues(alpha: 0.2)
              : Colors.transparent,
          child: Padding(
            padding: _margin.copyWith(top: 1, bottom: 1),
            child: _column(context, theme, menu),
          ),
        ),
      ),
    );
  }

  Widget _column(BuildContext context, ThemeData theme, _Menu? menu) => Column(
    crossAxisAlignment: mine
        ? CrossAxisAlignment.end
        : CrossAxisAlignment.start,
    children: [
      if (showSender)
        Padding(
          padding: const EdgeInsets.only(left: 12, bottom: 2),
          child: ExcludeSemantics(
            child: ProfileName(
              profiles: profiles,
              pubkey: message.sender,
              style: theme.textTheme.labelMedium,
            ),
          ),
        ),
      Row(
        key: menu?.anchor,
        mainAxisSize: MainAxisSize.min,
        // by the hour, not lost halfway up a tall bubble
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (mine) ?menu?.button,
          Flexible(
            child: menu == null
                ? _described(context)
                : _withMenu(context, menu),
          ),
          if (!mine) ?menu?.button,
        ],
      ),
      if (reactions.isNotEmpty)
        // over the edge of the bubble they are about
        Transform.translate(
          offset: const Offset(0, -6),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Wrap(
              spacing: 2,
              runSpacing: 2,
              alignment: mine ? WrapAlignment.end : WrapAlignment.start,
              children: [
                for (final MapEntry(key: emoji, value: senders)
                    in reactions.entries)
                  _ReactionChip(
                    emoji: emoji,
                    image: loadsImage ? chat.imageOf(message, emoji) : null,
                    senders: senders,
                    me: chat.me,
                    profiles: isGroup ? profiles : null,
                    onTap: onReact == null ? null : () => onReact!(emoji),
                    onLongPress: isGroup ? () => _showReactions(context) : null,
                  ),
              ],
            ),
          ),
        ),
    ],
  );

  /// Alignment and color say who wrote a message: a screen reader needs it
  /// in words.
  Widget _described(BuildContext context) => FutureBuilder(
    future: profiles.of(message.sender),
    builder: (context, sender) => FutureBuilder(
      future: answered == null ? null : profiles.of(answered!.sender),
      builder: (context, answeredSender) {
        final l10n = context.l10n;
        String nameOf(String pubkey) =>
            pubkey == chat.me ? l10n.you : profiles.nameOf(pubkey);
        final answered = this.answered;
        final answeredWho = answered == null ? '' : nameOf(answered.sender);
        final excerpt = answered == null
            ? null
            : _excerptOf(l10n, chat, answered);
        final file = message.file;
        return Semantics(
          container: true,
          // a file keeps the button that opens it
          excludeSemantics: file == null,
          // once the names are known, or it would be read twice
          liveRegion:
              announce &&
              sender.connectionState == ConnectionState.done &&
              (answered == null ||
                  answeredSender.connectionState == ConnectionState.done),
          label: [
            nameOf(message.sender),
            if (excerpt != null)
              l10n.inReplyTo(answeredWho, excerpt)
            else if (message.replyTo != null)
              l10n.answeredMessageUnavailable,
            if (file == null) namePayments(l10n, chat.textOf(message)),
            if (edited) l10n.edited,
            _hourOf(context, message.createdAt),
            if (message.expiresAt != null) l10n.disappearingMessage,
          ].join(', '),
          child: _bubble(context, answeredWho, excerpt),
        );
      },
    ),
  );

  Widget _bubble(BuildContext context, String answeredWho, String? excerpt) {
    final scheme = Theme.of(context).colorScheme;
    final (color, foreground) = found
        ? (scheme.tertiaryContainer, scheme.onTertiaryContainer)
        : mine
        ? (scheme.primary, scheme.onPrimary)
        : (scheme.surfaceContainer, scheme.onSurface);
    final content = _content(context, foreground);
    const round = Radius.circular(18);
    const tight = Radius.circular(4);
    // the bubbles of one sender join on their side
    final top = startsGroup ? round : tight;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
        decoration: BoxDecoration(
          color: color,
          borderRadius: mine
              ? BorderRadius.only(
                  topLeft: round,
                  topRight: top,
                  bottomLeft: round,
                  bottomRight: tight,
                )
              : BorderRadius.only(
                  topLeft: top,
                  topRight: round,
                  bottomLeft: tight,
                  bottomRight: round,
                ),
        ),
        child: message.replyTo == null && excerpt == null
            ? content
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(
                    child: _Quote(
                      excerpt: excerpt,
                      who: answeredWho,
                      foreground: foreground,
                      onTap: answered == null
                          ? null
                          : () => onShowAnswered(answered!),
                    ),
                  ),
                  content,
                ],
              ),
      ),
    );
  }

  Widget _content(BuildContext context, Color foreground) {
    final hour = _hour(context, foreground);
    if (message.file != null) {
      return _beside(
        FileContent(
          chat: chat,
          message: message,
          foreground: foreground,
          loadsImage: loadsImage,
        ),
        hour,
      );
    }
    final parts = _parts(foreground);
    final content = parts.length == 1 && parts.single is LinkText
        ? _beside(parts.single, hour)
        : _stacked(parts, hour);
    final previews = this.previews;
    final page = previews == null ? null : _pages.firstOrNull;
    if (previews == null || page == null) return content;
    return FutureBuilder(
      future: previews.of(page),
      initialData: previews.known(page),
      builder: (context, found) => switch (found.data) {
        null => content,
        final preview => _stacked([
          ...parts,
          LinkPreviewCard(
            preview: preview,
            foreground: foreground,
            onOpen: () => onOpenLink(page),
          ),
        ], hour),
      },
    );
  }

  /// The text, cut around the Cashu tokens and the Lightning invoices, which
  /// show as cards.
  List<Widget> _parts(Color foreground) {
    final text = chat.textOf(message);
    Widget words(String text) => LinkText(
      text,
      style: TextStyle(color: foreground, fontSize: 15, height: 1.4),
      onOpen: onOpenLink,
      emojis: loadsImage ? customEmojisOf(message.rumor) : const {},
      selectable: !_fingerFirst,
    );
    final cards = <({int start, int end, Widget? shown})>[
      for (final (:start, :end, :token) in cashuTokensIn(text))
        (
          start: start,
          end: end,
          shown: CashuCard(token: token, foreground: foreground),
        ),
      for (final (:start, :end, :invoice) in lightningInvoicesIn(text))
        (
          start: start,
          end: end,
          shown: LightningCard(
            invoice: invoice,
            foreground: foreground,
            onPay: onPay == null ? null : () => onPay!(invoice),
          ),
        ),
    ];
    if (cards.isEmpty) return [words(text)];
    return cutAround(text, cards, (between) {
      final trimmed = between.trim();
      return trimmed.isEmpty ? null : words(trimmed);
    }).nonNulls.toList();
  }

  Widget _stacked(List<Widget> parts, Widget hour) => SizedBox(
    width: parts.length == 1 ? 280 : 400,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (at, part) in parts.indexed) ...[
          if (at > 0) const SizedBox(height: 6),
          part,
        ],
        const SizedBox(height: 4),
        Align(alignment: Alignment.centerRight, child: hour),
      ],
    ),
  );

  Widget _beside(Widget content, Widget hour) => Wrap(
    alignment: WrapAlignment.end,
    crossAxisAlignment: WrapCrossAlignment.end,
    spacing: 10,
    children: [content, hour],
  );

  Widget _hour(BuildContext context, Color foreground) {
    final style = TextStyle(
      color: foreground.withValues(alpha: 0.8),
      fontSize: 11,
    );
    return ExcludeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (edited) ...[
            Text(context.l10n.edited, style: style),
            const SizedBox(width: 4),
          ],
          if (message.expiresAt != null) ...[
            Icon(Icons.timer_outlined, size: 12, color: style.color),
            const SizedBox(width: 3),
          ],
          Text(_hourOf(context, message.createdAt), style: style),
        ],
      ),
    );
  }
}

typedef _Menu = ({
  Widget button,
  bool isOpen,
  Key anchor,
  void Function(double y) openAt,
});

/// A right click on a message. Over a text it wins at once, or the text
/// selects a word and opens its own menu.
class _RightClick extends TapGestureRecognizer {
  bool overText = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    if (overText) resolve(GestureDisposition.accepted);
  }
}

/// What a finger does on a message: a long press where it is opens its menu,
/// a swipe to the right answers it. A mouse selects the text with both.
class _ByFinger extends StatefulWidget {
  /// Null for a message that has no menu.
  final void Function(Offset at)? onLongPress;

  /// Null for a message the user cannot answer.
  final VoidCallback? onSwipe;
  final Widget child;

  const _ByFinger({
    required this.onLongPress,
    required this.onSwipe,
    required this.child,
  });

  @override
  State<_ByFinger> createState() => _ByFingerState();
}

class _ByFingerState extends State<_ByFinger>
    with SingleTickerProviderStateMixin {
  static const _fingers = {PointerDeviceKind.touch, PointerDeviceKind.stylus};

  /// How far the message follows the finger, and from where it is answered.
  static const _reach = 64.0;
  static const _answersFrom = 48.0;

  /// How far the message is from its place.
  late final _moved = AnimationController(vsync: this, upperBound: _reach);

  /// Where the message would be under the finger, had it not moved.
  Offset _from = Offset.zero;

  /// From there to the finger, which goes further than the message.
  Offset _pull = Offset.zero;

  /// Not for a finger that went up or down more than aside: it was scrolling.
  bool get _answers =>
      _moved.value >= _answersFrom && _pull.dx > _pull.dy.abs();

  @override
  void dispose() {
    _moved.dispose();
    super.dispose();
  }

  void _follow(DragUpdateDetails details) {
    final answered = _answers;
    _pull = details.globalPosition - _from;
    _moved.value = _pull.dx;
    if (_answers && !answered) HapticFeedback.selectionClick();
  }

  void _release({required bool answers}) {
    if (answers && _answers) widget.onSwipe!();
    _moved.animateBack(
      0,
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final onLongPress = widget.onLongPress;
    final swipes = widget.onSwipe != null;
    if (onLongPress == null && !swipes) return widget.child;
    final settings = MediaQuery.maybeGestureSettingsOf(context);
    return RawGestureDetector(
      // a screen reader has the button of the menu
      excludeFromSemantics: true,
      gestures: {
        if (onLongPress != null)
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(supportedDevices: _fingers),
                (press) => press
                  ..gestureSettings = settings
                  ..onLongPressStart = (details) =>
                      onLongPress(details.globalPosition),
              ),
        if (swipes)
          HorizontalDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                HorizontalDragGestureRecognizer
              >(
                () =>
                    HorizontalDragGestureRecognizer(supportedDevices: _fingers),
                (swipe) => swipe
                  // twice as far as the list needs to scroll, which a thumb
                  // starts sideways
                  ..gestureSettings = DeviceGestureSettings(
                    touchSlop: 2 * (settings?.touchSlop ?? kTouchSlop),
                  )
                  // a message on its way back from another swipe is caught
                  // where it is
                  ..onStart = ((details) =>
                      _from = details.globalPosition - Offset(_moved.value, 0))
                  ..onUpdate = _follow
                  ..onEnd = ((_) => _release(answers: true))
                  ..onCancel = (() => _release(answers: false)),
              ),
      },
      child: AnimatedBuilder(
        animation: _moved,
        child: widget.child,
        // the message stays the last, or what it holds would start over
        builder: (context, child) => Stack(
          fit: StackFit.passthrough,
          children: [
            if (_moved.value > 0) Positioned.fill(child: _arrow(context)),
            Transform.translate(offset: Offset(_moved.value, 0), child: child),
          ],
        ),
      ),
    );
  }

  /// Comes out from under the message, and tells once it is far enough.
  Widget _arrow(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shown = min(_moved.value / _answersFrom, 1.0);
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: EdgeInsets.only(left: _margin.left),
        child: Opacity(
          opacity: shown,
          child: Transform.scale(
            scale: 0.5 + shown / 2,
            child: Icon(
              Icons.reply,
              color: _answers ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// Keeps the pointers off its child, which the keyboard and a screen reader
/// still reach: an [IgnorePointer] turns the screen reader away too.
class _OutOfReach extends SingleChildRenderObjectWidget {
  final bool isOut;

  const _OutOfReach({required this.isOut, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderOutOfReach()..isOut = isOut;

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderOutOfReach renderObject,
  ) => renderObject.isOut = isOut;
}

class _RenderOutOfReach extends RenderProxyBox {
  bool isOut = false;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      !isOut && super.hitTest(result, position: position);
}

/// A message beside the button of its menu, which a right click opens too.
/// Where there is a mouse, the button shows only on the message under it, or
/// once the keyboard is on it. Where a finger points, it shows only for the
/// keyboard and for a screen reader: a long press opens the menu.
class _MenuOnHover extends StatefulWidget {
  final PopupMenuItemBuilder<VoidCallback> items;

  /// Whether the menu opens on the left of the message, where it leaves it in
  /// sight, or on its right.
  final bool opensOnLeft;
  final Widget Function(BuildContext context, _Menu menu) builder;

  const _MenuOnHover({
    required this.items,
    required this.opensOnLeft,
    required this.builder,
  });

  @override
  State<_MenuOnHover> createState() => _MenuOnHoverState();
}

class _MenuOnHoverState extends State<_MenuOnHover> {
  /// On macOS, a mouse that leaves the window is no mouse any more to
  /// Flutter, yet it comes back: the buttons stay hidden.
  static var _mouseCame = false;

  bool _hovered = false;
  bool _focused = false;
  bool _open = false;

  /// The message and its button, which the menu stays clear of.
  final _anchor = GlobalKey();

  /// Opens the menu beside the message, from the height [y] down.
  Future<void> _openAt(double y) async {
    const gap = 8.0;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final anchor = _anchor.currentContext!.findRenderObject()! as RenderBox;
    final message =
        anchor.localToGlobal(Offset.zero, ancestor: overlay) & anchor.size;
    final top = overlay.globalToLocal(Offset(0, y)).dy;
    final width = overlay.size.width;
    setState(() => _open = true);
    final action = await showMenu<VoidCallback>(
      context: context,
      // a menu grows away from the larger inset: these pick its side
      position: widget.opensOnLeft
          ? RelativeRect.fromLTRB(width, top, width - message.left + gap, 0)
          : RelativeRect.fromLTRB(message.right + gap, top, width, 0),
      items: widget.items(context),
    );
    if (!mounted) return;
    setState(() => _open = false);
    action?.call();
  }

  @override
  Widget build(BuildContext context) {
    final mouse = RendererBinding.instance.mouseTracker;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: widget.builder(context, (
        isOpen: _open,
        anchor: _anchor,
        openAt: _openAt,
        button: ListenableBuilder(
          listenable: mouse,
          builder: (context, button) {
            _mouseCame |= mouse.mouseIsConnected;
            final shown =
                _hovered ||
                _focused ||
                _open ||
                MediaQuery.accessibleNavigationOf(context) ||
                !(_mouseCame || _fingerFirst);
            return _OutOfReach(
              // no finger opens the menu from where nothing shows
              isOut: !shown && !_mouseCame,
              child: Opacity(
                opacity: shown ? 1 : 0,
                // hidden from the eye only
                alwaysIncludeSemantics: true,
                child: button,
              ),
            );
          },
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: (focused) => setState(() => _focused = focused),
            child: Builder(
              builder: (button) => IconButton(
                tooltip: context.l10n.messageActions,
                icon: Semantics(
                  expanded: _open,
                  child: Icon(
                    Icons.more_horiz,
                    size: 18,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                // as tall as a bubble of one line
                style: IconButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => _openAt(
                  (button.findRenderObject()! as RenderBox)
                      .localToGlobal(Offset.zero)
                      .dy,
                ),
              ),
            ),
          ),
        ),
      )),
    );
  }
}

String _reactionTooltip(AppLocalizations l10n, String emoji, bool given) =>
    given ? l10n.removeReaction(emoji) : l10n.reactWith(emoji);

/// The reactions a tap gives, at the top of the menu of a message.
class _QuickReactions extends PopupMenuEntry<VoidCallback> {
  static const _emojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];

  /// Those the user already gave to the message.
  final Set<String> given;
  final void Function(String emoji) onReact;

  /// Opens the choice of every emoji, once the menu is closed.
  final VoidCallback onPickOther;

  const _QuickReactions({
    required this.given,
    required this.onReact,
    required this.onPickOther,
  });

  @override
  double get height => 48;

  @override
  bool represents(VoidCallback? value) => false;

  @override
  State<_QuickReactions> createState() => _QuickReactionsState();
}

class _QuickReactionsState extends State<_QuickReactions> {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        // a menu rounds its width up to a step of 56
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          for (final emoji in _QuickReactions._emojis)
            IconButton(
              tooltip: _reactionTooltip(
                context.l10n,
                emoji,
                widget.given.contains(emoji),
              ),
              // seven fit the width of a menu
              constraints: const BoxConstraints.tightFor(width: 36, height: 40),
              padding: EdgeInsets.zero,
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                backgroundColor: widget.given.contains(emoji)
                    ? scheme.primaryContainer
                    : null,
              ),
              icon: Text(emoji, style: const TextStyle(fontSize: 20)),
              onPressed: () =>
                  Navigator.of(context)
                      .pop<VoidCallback>(() => widget.onReact(emoji)),
            ),
          IconButton(
            tooltip: context.l10n.otherReactions,
            constraints: const BoxConstraints.tightFor(width: 36, height: 40),
            padding: EdgeInsets.zero,
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: const Icon(Icons.add_reaction_outlined, size: 22),
            onPressed: () =>
                Navigator.of(context).pop<VoidCallback>(widget.onPickOther),
          ),
        ],
      ),
    );
  }
}

/// A reaction under a message, with how many gave it. A tap gives it too, or
/// takes back the one of the user.
class _ReactionChip extends StatelessWidget {
  final String emoji;

  /// What [emoji] stands for, when it is a custom emoji (NIP-30).
  final Uri? image;
  final Set<String> senders;
  final String me;

  /// Null between two, where one knows who reacted.
  final Profiles? profiles;
  final VoidCallback? onTap, onLongPress;

  const _ReactionChip({
    required this.emoji,
    required this.image,
    required this.senders,
    required this.me,
    required this.profiles,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final profiles = this.profiles;
    if (profiles == null) return _chip(context, '');
    return _Names(
      profiles: profiles,
      pubkeys: senders.where((sender) => sender != me),
      builder: (names) => _chip(
        context,
        [
          if (names.isNotEmpty) names,
          if (senders.contains(me)) context.l10n.you,
        ].join(', '),
      ),
    );
  }

  Widget _chip(BuildContext context, String names) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    final count = senders.length;
    final given = senders.contains(me);
    final style = TextStyle(
      fontSize: 13,
      color: given ? scheme.onPrimaryContainer : scheme.onSurface,
    );
    return Tooltip(
      message: [
        if (names.isNotEmpty) names,
        if (onTap != null) _reactionTooltip(l10n, emoji, given),
      ].join('\n'),
      // a long press shows who reacted
      triggerMode: TooltipTriggerMode.manual,
      excludeFromSemantics: true,
      child: Semantics(
        container: true,
        button: onTap != null,
        onTap: onTap,
        onLongPress: onLongPress,
        onLongPressHint: onLongPress == null ? null : l10n.seeReactions,
        excludeSemantics: true,
        label: [
          l10n.reactionCount(emoji, count),
          if (names.isNotEmpty) names else if (given) l10n.youReacted,
        ].join(', '),
        child: Material(
          color: given ? scheme.primaryContainer : scheme.surfaceContainerHigh,
          // a rim, where it lies over the bubble
          shape: StadiumBorder(
            side: BorderSide(color: scheme.surface, width: 2),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            onLongPress: onLongPress,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: switch (image) {
                  null => Text(
                    count > 1 ? '$emoji $count' : emoji,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                  final image => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CustomEmoji(emoji, image, size: 18, style: style),
                      if (count > 1) Text(' $count', style: style),
                    ],
                  ),
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Who reacted to a message, and how.
class _ReactionsDialog extends StatelessWidget {
  final ChatService chat;
  final Profiles profiles;
  final ChatMessage message;

  /// Whether a custom emoji shows its image.
  final bool loadsImage;

  const _ReactionsDialog({
    required this.chat,
    required this.profiles,
    required this.message,
    required this.loadsImage,
  });

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.reactions),
    contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
    content: SizedBox(
      width: 420,
      child: ListenableBuilder(
        listenable: chat,
        builder: (context, _) => ListView(
          shrinkWrap: true,
          children: [
            for (final MapEntry(key: emoji, value: senders)
                in chat.reactionsOf(message).entries)
              for (final sender in senders)
                ListTile(
                  leading: Avatar(
                    chat: chat,
                    profiles: profiles,
                    pubkey: sender,
                  ),
                  title: sender == chat.me
                      ? Text(context.l10n.you)
                      : ProfileName(profiles: profiles, pubkey: sender),
                  trailing: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: switch (loadsImage
                        ? chat.imageOf(message, emoji)
                        : null) {
                      null => Text(
                        emoji,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 20),
                      ),
                      final image => CustomEmoji(
                        emoji,
                        image,
                        size: 24,
                        style: const TextStyle(fontSize: 20),
                      ),
                    },
                  ),
                ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.close),
      ),
    ],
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
